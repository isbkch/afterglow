import AppKit
import AfterglowCore
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct SnapshotOptions {
    var outputPath: String
    var width: CGFloat = 1728
    var height: CGFloat = 1117
    var scale: CGFloat = 2
    var dayOffset = 0
    var time: (hour: Int, minute: Int)?
    var clean = false
    var hoverMinute: Double?
    var selection: ClosedRange<Double>?
    var access = false
}

enum SnapshotCommand {
    static func isRequested(_ arguments: [String]) -> Bool {
        arguments.contains("--snapshot")
    }

    static func parse(_ arguments: [String]) -> SnapshotOptions? {
        var options: SnapshotOptions?
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--snapshot":
                index += 1
                guard index < arguments.count else { return nil }
                options = SnapshotOptions(outputPath: arguments[index])
            case "--size":
                index += 1
                guard index < arguments.count, let size = parseSize(arguments[index]) else { return nil }
                options?.width = size.width
                options?.height = size.height
            case "--scale":
                index += 1
                guard index < arguments.count, let scale = Double(arguments[index]), scale > 0 else { return nil }
                options?.scale = CGFloat(scale)
            case "--day-offset":
                index += 1
                guard index < arguments.count, let offset = Int(arguments[index]), offset >= 0 else { return nil }
                options?.dayOffset = offset
            case "--time":
                index += 1
                guard index < arguments.count, let minutes = parseTime(arguments[index]) else { return nil }
                options?.time = (Int(minutes) / 60, Int(minutes) % 60)
            case "--clean":
                options?.clean = true
            case "--hover":
                index += 1
                guard index < arguments.count, let minutes = parseTime(arguments[index]) else { return nil }
                options?.hoverMinute = Double(minutes)
            case "--select":
                index += 1
                guard index < arguments.count, let range = parseRange(arguments[index]) else { return nil }
                options?.selection = range
            case "--access":
                options?.access = true
            default:
                return nil
            }
            index += 1
        }
        return options
    }

    private static func parseSize(_ text: String) -> (width: CGFloat, height: CGFloat)? {
        let parts = text.lowercased().split(separator: "x")
        guard parts.count == 2,
              let width = Double(parts[0]),
              let height = Double(parts[1]),
              width > 0, height > 0 else { return nil }
        return (CGFloat(width), CGFloat(height))
    }

    private static func parseTime(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    private static func parseRange(_ text: String) -> ClosedRange<Double>? {
        let parts = text.split(separator: "-")
        guard parts.count == 2,
              let first = parseTime(String(parts[0])),
              let second = parseTime(String(parts[1])) else { return nil }
        let low = Double(min(first, second))
        let high = Double(max(first, second))
        guard high > low else { return nil }
        return low...high
    }

    @MainActor
    static func run(arguments: [String]) -> Never {
        guard let options = parse(arguments) else {
            FileHandle.standardError.write(Data("usage: Afterglow --snapshot out.png [--size 1728x1117] [--scale 2] [--day-offset 0] [--time 21:30] [--clean] [--hover 14:20] [--select 14:00-16:00] [--access]\n".utf8))
            exit(2)
        }
        let calendar = Calendar.current
        let base = Date()
        var components = calendar.dateComponents([.year, .month, .day], from: base)
        let hour = options.time?.hour ?? calendar.component(.hour, from: base)
        let minute = options.time?.minute ?? calendar.component(.minute, from: base)
        components.hour = hour
        components.minute = minute
        components.second = 0
        let now = calendar.date(from: components) ?? base

        let model = DayModel(
            snapshotAt: now,
            dayOffset: options.dayOffset,
            calendar: calendar,
            showAccessPanel: options.access
        )
        let scene = model.scene
        let span = max(1, scene.viewEnd - scene.viewStart)
        if let hover = options.hoverMinute {
            scene.hoverMinute = hover
            let unitX = min(1, max(0, (hover - scene.viewStart) / span))
            scene.pointer = CGPoint(x: unitX, y: SceneState.horizon - 0.14)
        }
        if let selection = options.selection {
            scene.selection = selection
            if options.hoverMinute == nil {
                let middle = (selection.lowerBound + selection.upperBound) / 2
                let unitX = min(1, max(0, (middle - scene.viewStart) / span))
                scene.pointer = CGPoint(x: unitX, y: 0.55)
            }
        }

        let pixelSize = CGSize(width: options.width * options.scale, height: options.height * options.scale)
        let sceneImage = SceneSnapshot.render(state: scene, size: pixelSize, time: 42) ?? fallbackScene(size: pixelSize)
        print(String(format: "gpu %.2f ms", SceneSnapshot.lastGPUTime * 1000))
        let overlayImage: CGImage? = options.clean ? nil : renderOverlay(model: model, size: CGSize(width: options.width, height: options.height), scale: options.scale)
        let finalImage = composite(scene: sceneImage, overlay: overlayImage, pixelSize: pixelSize)

        let outputURL = URL(fileURLWithPath: options.outputPath)
        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            FileHandle.standardError.write(Data("could not write \(options.outputPath)\n".utf8))
            exit(1)
        }
        CGImageDestinationAddImage(destination, finalImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            FileHandle.standardError.write(Data("could not finish writing \(options.outputPath)\n".utf8))
            exit(1)
        }
        exit(0)
    }

    @MainActor
    private static func renderOverlay(model: DayModel, size: CGSize, scale: CGFloat) -> CGImage? {
        let content = SceneOverlay(model: model)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
            .environment(\.afterglowFlatGlass, true)
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.cgImage
    }

    private static func fallbackScene(size: CGSize) -> CGImage {
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(colorSpace: colorSpace, components: [0.015, 0.02, 0.05, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private static func composite(scene: CGImage, overlay: CGImage?, pixelSize: CGSize) -> CGImage {
        let width = max(1, Int(pixelSize.width))
        let height = max(1, Int(pixelSize.height))
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(scene, in: rect)
        if let overlay {
            context.draw(overlay, in: rect)
        }
        return context.makeImage()!
    }
}

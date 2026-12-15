import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Clip {
    let transfer: String?
    let codec: FourCharCode
    let seconds: Double
    let audio: Bool

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await video.load(.formatDescriptions).first else {
            throw Problem("No readable video track.")
        }
        transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        codec = CMFormatDescriptionGetMediaSubType(format)
        seconds = try await asset.load(.duration).seconds
        audio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
    }
}

actor Converter {
    func export(_ input: URL, to folder: URL) async throws -> String {
        let source = try await Clip(input)
        guard source.transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String ||
              source.transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String else {
            throw Problem("Skipped. No HLG or PQ HDR tag detected.")
        }
        let files = FileManager.default
        let temp = folder.appendingPathComponent(".clearframe-\(UUID().uuidString).mp4")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/avconvert")
        process.arguments = ["--source", input.path, "--preset", "PresetHighestQuality", "--output", temp.path]
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw Problem("Export failed. Check free space and folder access.")
            }
            let result = try await Clip(temp)
            guard result.codec == kCMVideoCodecType_H264,
                  result.transfer == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String,
                  result.seconds > 0, abs(result.seconds - source.seconds) < 0.25,
                  !source.audio || result.audio else {
                throw Problem("Output failed the SDR, duration or audio check.")
            }
            let stem = input.deletingPathExtension().lastPathComponent + " SDR"
            var target = folder.appendingPathComponent(stem + ".mp4")
            var number = 2
            while files.fileExists(atPath: target.path) {
                target = folder.appendingPathComponent("\(stem) \(number).mp4")
                number += 1
            }
            try files.moveItem(at: temp, to: target)
            return target.lastPathComponent
        } catch {
            if files.fileExists(atPath: temp.path) {
                do { try files.removeItem(at: temp) }
                catch { throw Problem("Could not remove incomplete file \(temp.path)") }
            }
            throw error
        }
    }
}

struct ClipQueue {
    var files: [URL] = []
    var completed: [URL: String] = [:]
    var errors: [URL: String] = [:]
    var pending: [URL] { files.filter { completed[$0] == nil } }

    mutating func add(_ urls: [URL]) -> Int {
        let count = files.count
        var seen = Set(files)
        for url in urls where url.isFileURL {
            let file = url.standardizedFileURL
            if ["mov", "mp4", "m4v"].contains(file.pathExtension.lowercased()), seen.insert(file).inserted {
                files.append(file)
            }
        }
        return files.count - count
    }

    mutating func remove(_ url: URL) {
        let file = url.standardizedFileURL
        files.removeAll { $0 == file }
        completed[file] = nil
        errors[file] = nil
    }
}

#if CHECK
@main struct Check {
    static func main() async throws {
        let inputs = CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath: $0) }
        var queue = ClipQueue()
        precondition(queue.add(inputs) == 4)
        precondition(queue.add(inputs) == 0)
        queue.remove(inputs[0])
        precondition(queue.add([inputs[0]]) == 1)
        let converter = Converter()
        for file in queue.pending {
            do {
                queue.completed[file] = try await converter.export(file, to: URL(fileURLWithPath: CommandLine.arguments[1]))
            } catch { queue.errors[file] = error.localizedDescription }
        }
        print(queue.completed.values, queue.errors.values)
        precondition(queue.completed.count == 2 && queue.pending.count == 2)
        print("PASS multi-add, duplicate filtering, remove, re-add, batch, retry selection")
    }
}
#else
@main struct Clearframe: App {
    var body: some Scene { WindowGroup { BatchView() }.defaultSize(width: 660, height: 520) }
}

struct BatchView: View {
    @State private var queue = ClipQueue()
    @State private var current: URL?
    @State private var stop = false
    @State private var hovering = false
    @State private var note = ""
    @State private var destination: URL?
    private var busy: Bool { current != nil }
    private var count: Int { queue.pending.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "square.stack.3d.up.fill").font(.largeTitle).foregroundStyle(.teal)
                VStack(alignment: .leading) {
                    Text("Clearframe").font(.system(size: 24, weight: .semibold))
                    Text("HDR to SDR  ·  H.264 MP4").foregroundStyle(.secondary)
                }
                Spacer()
                Label("On this Mac", systemImage: "lock").foregroundStyle(.secondary)
            }
            dropArea
            if !queue.files.isEmpty {
                HStack {
                    Text("Videos (\(queue.files.count))").font(.headline)
                    Spacer()
                    Button("Clear all") { queue = ClipQueue(); note = ""; destination = nil }
                        .buttonStyle(.borderless).disabled(busy)
                }
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(queue.files, id: \.self) { file in
                            HStack {
                                Image(systemName: queue.completed[file] == nil ? "film" : "checkmark.circle.fill")
                                    .foregroundStyle(.teal)
                                VStack(alignment: .leading) {
                                    Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
                                    if let result = queue.completed[file] ?? queue.errors[file] {
                                        Text(result).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if current == file { ProgressView().controlSize(.small) }
                                if !busy {
                                    Button { queue.remove(file); note = "" } label: {
                                        Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                                    }.buttonStyle(.plain).help("Remove from queue")
                                }
                            }
                            Divider()
                        }
                    }
                }
            }
            if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
            HStack {
                if busy {
                    Button(stop ? "Stopping…" : "Stop after this clip") { stop = true }.disabled(stop)
                } else if let destination {
                    Button("Show latest folder") {
                        if !NSWorkspace.shared.open(destination) { note = destination.path }
                    }
                } else {
                    Text("Originals stay untouched.").foregroundStyle(.secondary)
                }
                Spacer()
                if !queue.files.isEmpty && !busy && count > 0 {
                    Button(count == 1 ? "Convert 1 video…" : "Convert \(count) videos…", action: convert)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        }.padding(26).frame(minWidth: 550, minHeight: 450)
    }

    private var dropArea: some View {
        let empty = queue.files.isEmpty
        return VStack(spacing: 12) {
            if empty {
                Image(systemName: "film.stack").font(.system(size: 42)).foregroundStyle(.teal)
                Text("Drop your videos here").font(.title2)
                Text("Select multiple MOV, MP4 or M4V files at once.").foregroundStyle(.secondary)
            }
            HStack {
                if !empty { Text("Drop more videos here").foregroundStyle(.secondary) }
                Button(empty ? "Choose videos…" : "Add videos…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie, .init(filenameExtension: "m4v") ?? .movie]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { add(panel.urls) }
                }.controlSize(.large).disabled(busy)
            }
        }
        .frame(maxWidth: .infinity, minHeight: empty ? 200 : 64, maxHeight: empty ? .infinity : 64)
        .background(Color.teal.opacity(hovering ? 0.22 : 0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.teal.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
        .dropDestination(for: URL.self) { urls, _ in
            guard !busy else { return false }
            return add(urls)
        } isTargeted: { hovering = $0 && !busy }
    }

    @discardableResult private func add(_ urls: [URL]) -> Bool {
        let added = queue.add(urls)
        note = added == urls.count ? "" : "Added \(added). Duplicates and unsupported files were skipped."
        return added > 0
    }

    private func convert() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save SDR copies here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let batch = queue.pending
        current = batch.first
        stop = false
        destination = folder
        Task {
            let converter = Converter()
            var saved = 0
            for (index, file) in batch.enumerated() {
                if stop { break }
                current = file
                queue.errors[file] = nil
                note = "Converting \(index + 1) of \(batch.count)  ·  \(file.lastPathComponent)"
                do {
                    queue.completed[file] = try await converter.export(file, to: folder)
                    saved += 1
                } catch { queue.errors[file] = error.localizedDescription }
            }
            note = "\(saved) saved this round  ·  \(count) remaining"
            current = nil
        }
    }
}
#endif

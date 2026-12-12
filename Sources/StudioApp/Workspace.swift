import AVFoundation
import EngineCore
import SwiftUI

private let plate = Color(red: 0.090, green: 0.101, blue: 0.113)
private let panel = Color(red: 0.112, green: 0.125, blue: 0.137)
private let line = Color.white.opacity(0.09)
private let ink = Color(red: 0.74, green: 0.88, blue: 0.77)

struct Workspace: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if editor.snapshot == nil {
                startScreen
            } else {
                GeometryReader { viewport in
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            if editor.showingLibrary, viewport.size.width > 940 {
                                library.frame(width: 235)
                                Divider()
                            }
                            viewer
                            if editor.showingInspector {
                                Divider()
                                Inspector(editor: editor).frame(width: viewport.size.width < 1000 ? 230 : 265)
                            }
                        }
                        Divider()
                        Timeline(editor: editor)
                            .frame(height: max(200, min(315, viewport.size.height * 0.34)))
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                Image(systemName: editor.rendering ? "circle.dotted" : "checkmark.circle")
                    .foregroundStyle(ink)
                Text(editor.status).lineLimit(1)
                Spacer()
                if editor.rendering {
                    ProgressView(value: editor.progress).frame(width: 120)
                    Button("Stop") { editor.cancel() }.controlSize(.small)
                }
                if let snapshot = editor.snapshot {
                    Text("Revision \(snapshot.revision)").monospacedDigit()
                }
            }
            .font(.caption)
            .padding(.horizontal, 14).frame(height: 34)
            .foregroundStyle(.secondary)
            .background(panel)
        }
        .background(plate)
        .tint(ink)
        .alert("Studio action could not finish", isPresented: Binding(
            get: { editor.failure != nil }, set: { if !$0 { editor.failure = nil } })) {
                Button("OK") { editor.failure = nil }
            } message: {
                Text(editor.failure ?? "")
            }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: "film.stack").font(.title3).foregroundStyle(ink)
            VStack(alignment: .leading, spacing: 3) {
                Text(editor.snapshot?.project.name ?? "Video Engine").font(.system(size: 14, weight: .semibold))
                Text(editor.sequence?.name ?? "Production studio").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Button { editor.openProject() } label: { Label("Open project", systemImage: "folder") }
            if editor.snapshot != nil {
                Button { editor.importMedia() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                    .disabled(editor.opening)
                Button { editor.showingLibrary.toggle() } label: { Image(systemName: "sidebar.left") }
                    .accessibilityLabel("Toggle media and production notes")
                Button { editor.showingInspector.toggle() } label: { Image(systemName: "sidebar.right") }
                    .accessibilityLabel("Toggle inspector")
                Button { editor.render(export: true) } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .disabled(editor.rendering || (editor.sequence?.duration ?? 0) == 0)
            }
        }
        .padding(.horizontal, 18).frame(height: 58)
        .background(panel)
        .buttonStyle(.bordered)
    }

    private var startScreen: some View {
        VStack(alignment: .leading, spacing: 19) {
            Image(systemName: "film.stack").font(.system(size: 35, weight: .light)).foregroundStyle(ink)
            Text("Video Engine").font(.system(size: 39, weight: .semibold, design: .default))
            HStack {
                Button("New project") { editor.newProject() }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button("Open project") { editor.openProject() }
                Button("Open test project") { editor.testProject() }.disabled(editor.opening)
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
        .padding(44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Workspace", selection: $editor.workspaceArea) {
                Text("Media").tag("Media")
                Text("Motion").tag("Motion")
                Text("Notes").tag("Notes")
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(13)
            Divider()
            if editor.workspaceArea == "Media" {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if editor.media.isEmpty {
                            Button("Import your first source") { editor.importMedia() }.padding(12)
                        }
                        ForEach(editor.media) { asset in
                            HStack(spacing: 9) {
                                Button { editor.preview(asset) } label: {
                                    Image(systemName: asset.kind == .audio ? "waveform" : "film")
                                        .font(.system(size: 15, weight: .medium)).foregroundStyle(ink).frame(width: 25)
                                }
                                .buttonStyle(.plain).help("Preview \(asset.name)")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(asset.name).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                                    Text(asset.kind.rawValue.capitalized + " · " + asset.origin.rawValue.capitalized)
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button { editor.add(asset) } label: { Image(systemName: "plus.circle") }
                                    .buttonStyle(.plain).accessibilityLabel("Add \(asset.name) to timeline")
                            }
                            .padding(.vertical, 10).padding(.horizontal, 11)
                            Divider()
                        }
                    }
                }
            } else if editor.workspaceArea == "Motion" {
                motion
            } else if let editorial = editor.snapshot?.project.editorial {
                Notes(editor: editor, editorial: editorial).id(editor.snapshot?.project.id)
            }
            Spacer(minLength: 0)
        }
        .background(panel)
    }

    private var motion: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Button("Import scene JSON") { editor.importMotion() }
                ForEach(editor.scenes) { scene in
                    Button { editor.selectScene(scene) } label: {
                        HStack {
                            Image(systemName: "square.on.square")
                            Text(scene.name).lineLimit(2)
                            Spacer()
                            if editor.activeScene?.id == scene.id { Image(systemName: "checkmark") }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                }
                if editor.activeScene != nil {
                    Divider()
                    TextEditor(text: $editor.sceneConfig)
                        .font(.system(.caption, design: .monospaced)).frame(minHeight: 135)
                        .accessibilityLabel("B-roll scene configuration")
                    Button("Save scene revision") { editor.saveMotion() }
                    Button("Render and add to timeline") { editor.renderMotion() }
                        .disabled(!editor.brollReady || editor.rendering)
                }
                if !editor.brollReady { Button("Set local B-roll adapter…") { editor.configureMotion() } }
            }.padding(12)
        }
    }

    private var viewer: some View {
        VStack(spacing: 0) {
            HStack {
                Text(editor.readiness).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if let sequence = editor.sequence {
                    Text("\(sequence.canvas.width) × \(sequence.canvas.height) · \(sequence.rate.value.formatted(.number.precision(.fractionLength(0...2)))) fps")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).frame(height: 36)
            Group {
                if let frame = editor.previewFrame {
                    Image(decorative: frame, scale: 1)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Rendered preview")
                } else if editor.previewURL != nil {
                    VStack(spacing: 10) {
                        Image(systemName: editor.sourcePreview ? "waveform" : "play.rectangle")
                            .font(.system(size: 27, weight: .light))
                        Text(editor.sourcePreview ? (editor.sourceName ?? "Source") : "Loading preview")
                            .font(.caption)
                    }.foregroundStyle(.secondary)
                     .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "rectangle.inset.filled.and.person.filled")
                            .font(.system(size: 29, weight: .light)).foregroundStyle(.secondary)
                        Text("Sequence preview").font(.headline)
                        Button("Render preview") { editor.render(export: false) }
                            .disabled(editor.rendering || (editor.sequence?.duration ?? 0) == 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.43))
            .padding(.horizontal, 12)
            HStack(spacing: 9) {
                Button { editor.movePlayhead(to: 0) } label: { Image(systemName: "backward.end") }
                    .accessibilityLabel("Go to start")
                Button { editor.togglePlayback() } label: { Image(systemName: "playpause") }
                    .accessibilityLabel("Play or pause")
                Text(timecode(editor.frame, rate: editor.sequence?.rate ?? .fps25))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .frame(minWidth: 106)
                Spacer()
                Button("Render preview") { editor.render(export: false) }
                    .disabled(editor.rendering || (editor.sequence?.duration ?? 0) == 0)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 12).frame(height: 46)
        }
    }
}

private struct Notes: View {
    @ObservedObject var editor: Editor
    @StateObject private var draft: EditorialDraft

    init(editor: Editor, editorial: Editorial) {
        self.editor = editor
        _draft = StateObject(wrappedValue: EditorialDraft(editorial))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Brief").font(.caption.bold())
                TextEditor(text: $draft.value.brief).frame(minHeight: 60)
                Text("Sources").font(.caption.bold())
                TextEditor(text: $draft.value.research).frame(minHeight: 60)
                Text("Spoken script").font(.caption.bold())
                TextEditor(text: $draft.value.script).frame(minHeight: 80)
                Button("Save production notes") { editor.updateEditorial(draft.value) }
            }.padding(12)
        }
    }
}

private struct Inspector: View {
    @ObservedObject var editor: Editor
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "slider.horizontal.3").foregroundStyle(ink)
                Text("Inspector").font(.headline)
                Spacer()
            }.padding(13)
            Divider()
            if let clip = editor.selectedClip {
                ClipFields(editor: editor, clip: clip).id(clip.id)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Sequences").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(editor.snapshot?.project.sequences ?? []) { sequence in
                            Button { editor.changeSequence(sequence.id) } label: {
                                HStack {
                                    Image(systemName: sequence.canvas.width < sequence.canvas.height ? "rectangle.portrait" : "rectangle")
                                    Text(sequence.name).lineLimit(2)
                                    Spacer()
                                    if sequence.id == editor.sequenceID { Image(systemName: "checkmark").foregroundStyle(ink) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                        }
                        Divider()
                        Button("New portrait variant") { editor.branch(to: .portrait, name: "Portrait variant") }
                        Button("New landscape variant") { editor.branch(to: .landscape, name: "Landscape variant") }
                        if editor.sequence?.reel != nil {
                            Button("Check Instagram Reel") { editor.checkReel() }
                                .disabled(editor.rendering)
                        }
                        Button("Export captions…") { editor.exportCaptions() }
                            .disabled(editor.sequence?.clips.contains(where: { $0.text != nil }) != true)
                    }.padding(13)
                }
            }
            Spacer(minLength: 0)
        }.background(panel)
    }
}

private struct ClipFields: View {
    @ObservedObject var editor: Editor
    @StateObject private var draft: ClipDraft

    init(editor: Editor, clip: Clip) {
        self.editor = editor
        _draft = StateObject(wrappedValue: ClipDraft(clip))
    }

    private var clip: Clip { draft.value }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text(clip.asset.flatMap { editor.snapshot?.project.assets[$0]?.name } ?? "Caption")
                    .font(.headline)
                if clip.text != nil {
                    TextField("Caption", text: Binding(get: { clip.text ?? "" }, set: { draft.value.text = $0 }), axis: .vertical)
                    frameField("Start frame", value: $draft.value.start)
                    frameField("Duration in frames", value: $draft.value.duration)
                } else {
                    frameField("Start frame", value: $draft.value.start)
                    frameField("Duration in frames", value: $draft.value.duration)
                    numberField("Source start in seconds", value: $draft.value.source)
                    numberField("Playback rate", value: $draft.value.playbackRate)
                    if editor.sequence?.tracks.first(where: { $0.id == clip.track })?.role == .audio {
                        numberField("Gain", value: $draft.value.gain)
                    } else {
                        Divider()
                        Text("Placement").font(.caption.bold()).foregroundStyle(.secondary)
                        Picker("Fit", selection: $draft.value.appearance.fit) {
                            Text("Contain").tag(Fill.contain)
                            Text("Cover").tag(Fill.cover)
                        }
                        numberField("X", value: $draft.value.appearance.frame.x)
                        numberField("Y", value: $draft.value.appearance.frame.y)
                        numberField("Width", value: $draft.value.appearance.frame.width)
                        numberField("Height", value: $draft.value.appearance.frame.height)
                        numberField("Opacity", value: $draft.value.appearance.opacity)
                        numberField("Saturation", value: $draft.value.appearance.saturation)
                    }
                }
                frameField("Fade in frames", value: $draft.value.appearance.fadeIn)
                frameField("Fade out frames", value: $draft.value.appearance.fadeOut)
                Button("Apply clip changes") { editor.replace(clip) }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            }
            .textFieldStyle(.roundedBorder)
            .padding(13)
        }
        .onChange(of: editor.selectedClip) { _, value in if let value { draft.value = value } }
    }

    private func frameField(_ title: String, value: Binding<Int>) -> some View {
        HStack { Text(title).font(.caption); Spacer(); TextField(title, value: value, format: .number).labelsHidden().frame(width: 70) }
    }
    private func numberField(_ title: String, value: Binding<Double>) -> some View {
        HStack { Text(title).font(.caption); Spacer(); TextField(title, value: value, format: .number).labelsHidden().frame(width: 70) }
    }
}

private func timecode(_ frame: Int, rate: Rate) -> String {
    let fps = Int(rate.value.rounded()), value = max(0, frame)
    return String(format: "%02d:%02d:%02d:%02d", value / fps / 3600, value / fps / 60 % 60, value / fps % 60, value % fps)
}

private struct Timeline: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Text("Timeline").font(.headline)
                Divider().frame(height: 15)
                Button { editor.history(redo: false) } label: { Image(systemName: "arrow.uturn.backward") }.help("Undo")
                Button { editor.history(redo: true) } label: { Image(systemName: "arrow.uturn.forward") }.help("Redo")
                Button { editor.split() } label: { Image(systemName: "scissors") }.help("Split selected clip")
                    .disabled(editor.selected == nil)
                Button { editor.delete() } label: { Image(systemName: "trash") }.help("Remove selected clip")
                    .disabled(editor.selected == nil)
                Button { editor.addMarker() } label: { Image(systemName: "bookmark") }.help("Add marker")
                Button { editor.addCaption() } label: { Image(systemName: "captions.bubble") }.help("Add caption")
                Menu("Add track") {
                    ForEach(Role.allCases, id: \.self) { role in Button(role.rawValue.capitalized) { editor.addTrack(role) } }
                }
                Spacer()
                Slider(value: $editor.timelineZoom, in: 1...6).frame(width: 86).accessibilityLabel("Timeline zoom")
            }
            .buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 38)
            Divider()
            if let sequence = editor.sequence {
                GeometryReader { space in
                    let duration = max(sequence.duration + Int(sequence.rate.value), Int(sequence.rate.value * 10))
                    let plotted = max(380, space.size.width - 165) * editor.timelineZoom
                    let scale = plotted / Double(duration)
                    ScrollView([.horizontal, .vertical]) {
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                Text("Tracks").font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary).frame(width: 164, height: 26, alignment: .leading)
                                    .padding(.leading, 9)
                                ForEach(sequence.tracks) { track in
                                    HStack(spacing: 7) {
                                        Text(track.name).font(.caption).lineLimit(1)
                                        Spacer()
                                        Button { editor.trackToggle(track, lock: false) } label: {
                                            Image(systemName: track.enabled ? "eye" : "eye.slash")
                                        }.buttonStyle(.plain).help("Toggle \(track.name)")
                                        Button { editor.trackToggle(track, lock: true) } label: {
                                            Image(systemName: track.locked ? "lock" : "lock.open")
                                        }.buttonStyle(.plain).help("Lock \(track.name)")
                                    }.frame(height: 39).padding(.horizontal, 9)
                                    Divider()
                                }
                            }.frame(width: 164).background(panel)
                            ZStack(alignment: .topLeading) {
                                VStack(spacing: 0) {
                                    ruler(sequence, duration: duration, scale: scale, width: plotted)
                                    ForEach(sequence.tracks) { track in
                                        row(track, from: sequence, scale: scale, width: plotted)
                                        Divider()
                                    }
                                }
                                Rectangle()
                                    .fill(ink).frame(width: 1)
                                    .offset(x: Double(editor.frame) * scale)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }
            }
        }.background(panel)
    }

    private func ruler(_ sequence: EngineCore.Sequence, duration: Int, scale: Double, width: Double) -> some View {
        let fps = Int(sequence.rate.value.rounded())
        let strideSize = max(fps, Int(85 / max(0.001, scale)) / fps * fps)
        let ticks = Array(stride(from: 0, to: duration, by: strideSize))
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.black.opacity(0.22))
            ForEach(ticks, id: \.self) { tick in
                Text(timecode(tick, rate: sequence.rate)).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary).offset(x: Double(tick) * scale + 4, y: 7)
                Rectangle().fill(line).frame(width: 1, height: 6)
                    .offset(x: Double(tick) * scale, y: 20)
            }
            ForEach(sequence.markers) { marker in
                Image(systemName: "bookmark.fill").font(.system(size: 7))
                    .foregroundStyle(.yellow).offset(x: Double(marker.frame) * scale, y: 1)
                    .help(marker.name)
            }
        }.frame(width: width, height: 26)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in editor.movePlayhead(to: Int(point.x / scale)) }
    }

    private func row(_ track: Track, from sequence: EngineCore.Sequence, scale: Double, width: Double) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(Color.black.opacity(0.17))
            ForEach(sequence.clips.filter { $0.track == track.id }) { clip in
                let title = clip.text ?? clip.asset.flatMap { editor.snapshot?.project.assets[$0]?.name } ?? "Clip"
                let tone: Color = track.role == .video ? .teal : track.role == .audio ? .green : .orange
                Button {
                    editor.selected = clip.id
                    editor.movePlayhead(to: clip.start)
                    editor.showingInspector = true
                } label: {
                    Text(title).font(.system(size: 11, weight: .medium))
                        .lineLimit(1).padding(.horizontal, 6)
                        .frame(width: max(6, Double(clip.duration) * scale - 1), height: 30, alignment: .leading)
                        .background(tone.opacity(track.enabled ? 0.33 : 0.12), in: .rect(cornerRadius: 3))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(
                            editor.selected == clip.id ? .white.opacity(0.85) : tone.opacity(0.25), lineWidth: 1))
                }
                .buttonStyle(.plain).offset(x: Double(clip.start) * scale)
                .help(title)
            }
        }.frame(width: width, height: 39)
    }
}

private final class EditorialDraft: ObservableObject {
    @Published var value: Editorial
    init(_ value: Editorial) { self.value = value }
}

private final class ClipDraft: ObservableObject {
    @Published var value: Clip
    init(_ value: Clip) { self.value = value }
}

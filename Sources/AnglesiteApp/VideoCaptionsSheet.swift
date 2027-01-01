import AnglesiteCore
import AVKit
import SwiftUI

/// Draft Captions… and Edit Captions… in the inspector of a Video Player: the Mac writes what people
/// say, and the owner corrects it beside the video before it is on the site.
struct VideoCaptionsSheet: View {
    @Bindable var model: VideoCaptionsModel
    let subject: VideoCaptionsModel.Subject
    @State private var player = AVPlayer()
    @State private var isConfirmingDiscard = false
    @FocusState private var focusedRow: Int?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: subject.isDraft ? String(localized: "Draft Captions") : String(localized: "Edit Captions"),
                subtitle: subject.title
            ) {
                Image(systemName: "captions.bubble").font(.title3)
            }
            Divider()
            switch model.step {
            case .setup, .listening: setup
            case .checking, .adding: check
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 440, idealHeight: 600)
        .interactiveDismissDisabled(model.hasUnsavedWork)
        .task { player.replaceCurrentItem(with: AVPlayerItem(url: subject.video)) }
        .onDisappear { player.pause() }
        .confirmationDialog("Discard these captions?", isPresented: $isConfirmingDiscard) {
            Button("Discard", role: .destructive) { model.close() }
        } message: {
            Text("Your corrections go away. Your site doesn't change.")
        }
    }

    // MARK: Choosing the language

    private var setup: some View {
        Form {
            Section {
                Picker("Language of the speech", selection: $model.language) {
                    Text("Choose a Language").tag("")
                    ForEach(model.languages ?? [], id: \.tag) { language in
                        Text(language.name).tag(language.tag)
                    }
                }
                .disabled(model.languages?.isEmpty ?? true || model.step == .listening)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your Mac listens to the video and writes the captions. The sound isn't sent to a service, and it's free.")
                    Text("The first time you use a language, your Mac downloads it from Apple.")
                    Text("The draft isn't part of your site. You check it first, and then you add it.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.languages?.isEmpty == true {
                StatusLabel("This Mac can't write captions. Choose a captions file instead.", tone: .warning)
            }
            if model.step == .listening {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Listening to the video…")
                }
            }
            if let failure = model.failure { failureView(failure) }
        }
        .formStyle(.grouped)
        .frame(maxHeight: .infinity)
    }

    // MARK: Correcting the captions

    private var check: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                VideoPlayer(player: player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .accessibilityLabel("Video")
                Text("Play the video and correct the words. A computer can hear names, prices and places wrong.")
                Text("Add a sound when visitors need it to understand the video, such as [applause].")
                    .foregroundStyle(.secondary)
                Button("Add Caption Here", systemImage: "plus") {
                    player.pause()
                    let time = player.currentTime().seconds
                    let row = model.addRow(at: time.isFinite ? max(time, 0) : 0)
                    // The list has the new row after this update.
                    Task { focusedRow = row }
                }
                .help("Add a caption at the time where the video is now")
            }
            .frame(width: 320)
            .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($model.rows) { $row in
                    CaptionRow(text: $row.cue.text, start: row.cue.start, language: model.language, play: { play(row.cue) }) {
                        model.remove(row.id)
                    }
                    .focused($focusedRow, equals: row.id)
                }
            }
            .listStyle(.inset)
        }
        .font(.callout)
        .padding(16)
        .disabled(model.step == .adding)
    }

    private func play(_ cue: WebVTT.Cue) {
        let player = player
        Task {
            _ = await player.seek(to: CMTime(seconds: cue.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        }
    }

    // MARK: The end of the sheet

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.step == .checking || model.step == .adding {
                if let failure = model.failure { failureView(failure) }
                if subject.isDraft {
                    Toggle("I checked the captions against the video", isOn: $model.isChecked)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    if model.hasUnsavedWork { isConfirmingDiscard = true } else { model.close() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(model.step == .adding)
                if model.step == .checking || model.step == .adding {
                    Button(subject.isDraft ? "Add Captions" : "Save Captions") { Task { await model.add() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canAdd)
                } else {
                    Button("Make Draft") { Task { await model.listen() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canListen)
                }
            }
        }
        .padding(16)
    }

    @ViewBuilder private func failureView(_ failure: OwnerFacingCopy.Failure) -> some View {
        StatusLabel(failure.summary, tone: .warning).font(.callout)
        if let detail = failure.detail { FailureDetailsView(detail: detail) }
    }
}

/// One of the captions, with the time at which it shows.
private struct CaptionRow: View {
    @Binding var text: String
    let start: TimeInterval
    let language: String
    let play: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: play) {
                Label {
                    Text(verbatim: time).monospacedDigit()
                } icon: {
                    Image(systemName: "play.fill")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Play from \(time)")
            .help("Play the video from here")
            TextField("Caption", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .accessibilityLabel("Caption at \(time)")
                .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove the caption at \(time)")
                .help("Remove this caption")
        }
    }

    private var time: String { Duration.seconds(start).formatted(.time(pattern: .minuteSecond)) }
    private var isRightToLeft: Bool {
        !language.isEmpty && Locale.Language(identifier: language).characterDirection == .rightToLeft
    }
}

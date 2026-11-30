import SwiftUI

struct WatchChatView: View {
    let chat: WatchChat
    let connection: WatchChatConnection
    let preferences: WatchChatPreferences

    @Environment(\.scenePhase) private var scenePhase
    @State private var session: WatchChatSession
    @State private var isAtLatest = true
    @State private var showsActions = false

    init(chat: WatchChat, connection: WatchChatConnection, preferences: WatchChatPreferences) {
        self.chat = chat
        self.connection = connection
        self.preferences = preferences
        _session = State(initialValue: WatchChatSession(chat: chat, connection: connection, preferences: preferences))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                transcript
            }
            .contentMargins(.horizontal, 12, for: .scrollContent)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 32
            } action: { _, nearEnd in
                isAtLatest = nearEnd
            }
            .onChange(of: session.messages.last?.id) { oldID, _ in
                if oldID == nil || isAtLatest || session.isSending {
                    proxy.scrollTo("latest", anchor: .bottom)
                }
            }
            .onChange(of: session.hasDraft) { _, hasDraft in
                if hasDraft { proxy.scrollTo("latest", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .navigationTitle(chat.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showsActions = true
                } label: {
                    Image(systemName: preferences.voiceMode ? "waveform" : "ellipsis")
                        .foregroundStyle(WatchPalette.primary)
                }
                .accessibilityLabel("Chat actions")
                .accessibilityIdentifier("watch.chat.actions")
            }
        }
        .sheet(isPresented: $showsActions) {
            WatchChatActions(chat: chat, preferences: preferences)
        }
        .task(id: scenePhase == .active && connection.isReachable) {
            guard scenePhase == .active, connection.isReachable else { return }
            await session.monitor()
        }
        .onChange(of: preferences.voiceMode) { _, enabled in
            if !enabled { session.speaker.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.speaker.stop() }
        }
        .onDisappear { session.speaker.stop() }
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if session.nextBefore != nil { earlierMessages }
            ForEach(session.messages) { message in
                WatchChatMessageRow(message: message)
            }
            statusLine
            if session.hasDraft { draftEditor }
            if let error = session.sendError {
                VStack(alignment: .leading, spacing: 3) {
                    WatchStatusLine(title: "Message didn’t send", symbol: "exclamationmark.circle", tint: WatchPalette.primary)
                    Text(error).font(.caption).foregroundStyle(WatchPalette.muted)
                }
            }
            Color.clear.frame(height: 1).id("latest").accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 5)
        .padding(.bottom, 8)
    }

    private var earlierMessages: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                Task { await session.loadEarlier() }
            } label: {
                if session.isLoadingEarlier {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading earlier messages")
                } else {
                    Label("Earlier messages", systemImage: "arrow.up")
                }
            }
            .buttonStyle(WatchActionStyle(prominent: false))
            .disabled(!connection.isReachable || session.isLoadingEarlier)
            if let error = session.earlierError {
                Text(error).font(.caption).foregroundStyle(WatchPalette.muted)
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if !connection.isReachable {
            WatchStatusLine(title: "iPhone offline", symbol: "iphone.slash", tint: WatchPalette.primary)
        } else if let error = session.historyError {
            VStack(alignment: .leading, spacing: 6) {
                WatchStatusLine(title: "Can’t load messages", symbol: "exclamationmark.circle", tint: WatchPalette.primary)
                Text(error).font(.caption).foregroundStyle(WatchPalette.muted)
                Button("Retry", systemImage: "arrow.clockwise") { Task { await session.refresh() } }
                    .buttonStyle(WatchActionStyle(prominent: false))
            }
        } else if session.status == nil || session.status == .working {
            WatchProgressLine(title: session.status == nil ? "Loading chat…" : "Agent is working…")
        } else if session.status == .needsAttention {
            WatchStatusLine(title: "Continue on iPhone", symbol: "iphone", tint: WatchPalette.primary)
        } else if session.status == .interrupted {
            WatchStatusLine(title: "Agent stopped", symbol: "pause.circle")
        } else if session.messages.isEmpty {
            WatchStatusLine(title: "No messages yet", symbol: "bubble.left")
        }
    }

    private var draftEditor: some View {
        @Bindable var session = session
        return VStack(alignment: .leading, spacing: 4) {
            WatchSectionHeading(title: "Draft")
            TextField("Edit draft", text: $session.draft)
                .font(.footnote)
                .accessibilityLabel("Edit draft")
                .accessibilityIdentifier("watch.chat.draft")
        }
    }

    private var actions: some View {
        HStack(spacing: 7) {
            if session.hasDraft || session.isSending {
                Button {
                    Task { await session.send() }
                } label: {
                    if session.isSending {
                        ProgressView().controlSize(.small).accessibilityLabel("Sending message")
                    } else {
                        Label(session.sendError == nil ? "Send" : "Send again", systemImage: "arrow.up")
                    }
                }
                .buttonStyle(WatchActionStyle())
                .disabled(!session.canSend)
                .accessibilityIdentifier("watch.chat.send")
            } else {
                TextFieldLink(prompt: Text("Your message")) {
                    Label(preferences.voiceMode ? "Speak" : "Reply",
                          systemImage: preferences.voiceMode ? "mic.fill" : "square.and.pencil")
                } onSubmit: { text in
                    session.draft = text
                    if preferences.voiceMode { Task { await session.send() } }
                }
                .buttonStyle(WatchActionStyle())
                .accessibilityIdentifier("watch.chat.reply")
            }

            Button {
                if session.speaker.isSpeaking {
                    session.speaker.stop()
                } else if let reply = session.latestReply {
                    session.speaker.speak(reply.text)
                }
            } label: {
                Image(systemName: session.speaker.isSpeaking ? "stop.fill" : "speaker.wave.2")
            }
            .buttonStyle(WatchActionStyle(prominent: false, circular: true))
            .frame(width: 44)
            .disabled(session.latestReply == nil)
            .accessibilityLabel(session.speaker.isSpeaking ? "Stop audio" : "Play latest reply")
            .accessibilityIdentifier("watch.chat.play-reply")
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 3)
        .background(WatchPalette.canvas)
        .overlay(alignment: .top) {
            Rectangle().fill(WatchPalette.rule.opacity(0.6)).frame(height: 1)
                .accessibilityHidden(true)
        }
    }

}

private struct WatchChatActions: View {
    let chat: WatchChat
    let preferences: WatchChatPreferences
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        preferences.voiceMode.toggle()
                    } label: {
                        HStack(spacing: 7) {
                            Label("Voice mode", systemImage: "waveform")
                            Spacer(minLength: 0)
                            Text(preferences.voiceMode ? "On" : "Off")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(WatchPalette.muted)
                        }
                        .foregroundStyle(WatchPalette.primary)
                    }
                    .accessibilityLabel("Voice mode")
                    .accessibilityValue(preferences.voiceMode ? "On" : "Off")
                    .accessibilityIdentifier("watch.chat.voice-mode")
                    .listRowBackground(WatchPalette.surface)
                } footer: {
                    Text("Speak a message and hear the reply.")
                        .foregroundStyle(WatchPalette.muted)
                }
                Button {
                    preferences.togglePin(chat)
                } label: {
                    Label(preferences.isPinned(chat) ? "Unpin chat" : "Pin chat",
                          systemImage: preferences.isPinned(chat) ? "pin.slash" : "pin")
                }
                .accessibilityIdentifier("watch.chat.pin")
                .listRowBackground(WatchPalette.surface)
            }
            .navigationTitle("Chat actions")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct WatchChatMessageRow: View {
    let message: WatchChatMessage

    var body: some View {
        let isUser = message.role == .user
        VStack(alignment: .leading, spacing: 5) {
            if isUser {
                Text("You")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchPalette.primary)
            } else {
                Label("Sloppy", systemImage: "sparkle")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WatchPalette.primary)
            }
            Text(formattedText)
                .font(.body)
                .foregroundStyle(WatchPalette.primary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(isUser ? 8 : 0)
        .background {
            if isUser {
                RoundedRectangle(cornerRadius: 13).fill(WatchPalette.surface)
            }
        }
        .padding(.leading, isUser ? 16 : 0)
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    private var formattedText: AttributedString {
        (try? AttributedString(markdown: message.text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        ))) ?? AttributedString(message.text)
    }
}

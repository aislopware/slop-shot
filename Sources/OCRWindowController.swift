import SwiftUI
import Translation

// ─────────────────────────────────────────────────────────────────────────
// Cửa sổ kết quả OCR: ảnh vùng vừa chụp + chữ đọc được + nút dịch.
// Ý tưởng lấy từ macshot (OCRResultController) nhưng dựng bằng SwiftUI cho
// gọn, và dịch bằng framework Translation của Apple thay vì gọi API Google.
// ─────────────────────────────────────────────────────────────────────────
@MainActor
final class OCRWindowController {
    fileprivate final class WindowBox { weak var window: NSWindow? }

    private var window: NSWindow?

    func show(result: OCRResult, image: NSImage?) {
        dismiss()   // mỗi lần OCR mở 1 cửa sổ mới, khỏi chồng đống

        let box = WindowBox()
        let view = OCRResultView(result: result, image: image, windowBox: box)
        let host = NSHostingController(rootView: view)
        // Panel non-activating: thành key window ngay cả khi macOS từ chối activate
        // app (mở ngay sau phím tắt). NSWindow thường thì nằm đó nhưng không key →
        // cú kéo chuột đầu tiên chỉ để kích hoạt cửa sổ, bôi đen chữ không ăn.
        let win = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                          styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        box.window = win
        win.hidesOnDeactivate = false
        win.title = result.qrCodes.isEmpty ? "Text Recognition" : "Text & QR Recognition"
        win.titlebarAppearsTransparent = true      // nối liền với thanh công cụ bên dưới
        win.contentViewController = host
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 760, height: 440)
        win.center()

        // Chỉ xoá tham chiếu nếu cái đang đóng CHÍNH LÀ cửa sổ hiện tại. Không so
        // thì thông báo đóng của cửa sổ cũ (tới trễ) xoá nhầm cửa sổ mới → không
        // còn ai giữ nó, OCR lần sau mở ra rồi biến mất.
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: win, queue: .main) { [weak self, weak win] _ in
            MainActor.assumeIsolated {
                guard let self, self.window === win else { return }
                self.window = nil
            }
        }
        self.window = win
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    private var closeObserver: NSObjectProtocol?

    func dismiss() {
        let old = window
        window = nil
        old?.close()
    }
}

// ─────────────────────────────────────────────────────────────────────────
private struct OCRResultView: View {
    let result: OCRResult
    let image: NSImage?
    let windowBox: OCRWindowController.WindowBox

    @State private var text: String            // chữ gốc (sửa tay được)
    @State private var translatedText = ""     // bản dịch (cũng sửa tay được)
    @State private var hasTranslation = false
    @State private var showTranslated = false
    @State private var target: String
    @State private var config: TranslationSession.Configuration?
    @State private var busy = false
    @State private var error: String?
    @State private var copied = false
    @State private var keyMonitor: Any?

    init(result: OCRResult, image: NSImage?, windowBox: OCRWindowController.WindowBox) {
        self.result = result
        self.image = image
        self.windowBox = windowBox
        _text = State(initialValue: result.text)
        _target = State(initialValue: TranslationService.suggestedTarget(for: result.text))
    }

    private var shown: String { showTranslated ? translatedText : text }
    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                if let image {
                    preview(image)
                    Divider()
                }
                editor
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 440)
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
        // Apple chỉ cấp TranslationSession qua modifier này; đổi config = chạy dịch.
        .translationTask(config) { session in
            do {
                let response = try await session.translate(text)
                translatedText = response.targetText
                hasTranslation = true
                showTranslated = true
                error = nil
            } catch {
                self.error = "Translation failed: \(error.localizedDescription)"
            }
            busy = false
        }
    }

    // ── Thanh công cụ: xem bản nào + dịch sang ngôn ngữ nào ───────────────
    private var toolbar: some View {
        HStack(spacing: 12) {
            if hasTranslation {
                Picker("", selection: $showTranslated) {
                    Text("Original").tag(false)
                    Text(TranslationService.name(of: target)).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(minWidth: 150, idealWidth: 260, maxWidth: 260)
            } else {
                Label("Recognized text", systemImage: "text.viewfinder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            // Nhóm bên phải để .fixedSize() → khung cửa sổ hẹp lại thì phần bên
            // trái co, còn picker + nút Translate không bao giờ bị cắt chữ.
            HStack(spacing: 8) {
                Picker("", selection: $target) {
                    ForEach(TranslationService.languages) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }
                .labelsHidden()
                .frame(width: 165)
                .help("Language to translate into")
                .onChange(of: target) { _, new in
                    TranslationService.target = new
                    hasTranslation = false      // đổi ngôn ngữ → bản dịch cũ hết giá trị
                    translatedText = ""
                    showTranslated = false
                }

                Button(action: translate) {
                    HStack(spacing: 6) {
                        if busy {
                            ProgressView().controlSize(.small).scaleEffect(0.65)
                                .frame(width: 13, height: 13)
                        } else {
                            Image(systemName: "globe")
                        }
                        Text("Translate")
                    }
                    .frame(width: 92)           // chốt bề rộng → chữ không bị "…"
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(busy || isBlank)
            }
            .fixedSize()
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // ── Cột trái: ảnh vùng vừa chụp, để đối chiếu OCR đọc đúng chưa ───────
    private func preview(_ image: NSImage) -> some View {
        VStack(spacing: 10) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.14)))
                .shadow(color: .black.opacity(0.22), radius: 7, y: 3)

            Text("\(Int(image.size.width.rounded())) × \(Int(image.size.height.rounded())) pt")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 268)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    // ── Vùng chữ ─────────────────────────────────────────────────────────
    private var editor: some View {
        // Cả bản gốc lẫn bản dịch đều sửa tay được — OCR sai 1 chữ thì gõ lại
        // rồi Copy, khỏi phải mang sang app khác mới sửa được.
        ZStack {
            TextEditor(text: showTranslated ? $translatedText : $text)
                .font(.system(size: 14))
                .lineSpacing(2)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            if isBlank && !hasTranslation {
                VStack(spacing: 6) {
                    Image(systemName: "text.badge.xmark")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("No text found in this capture")
                        .foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
            }

            if busy {
                // Lần dịch đầu tiên Apple phải tải gói ngôn ngữ về nên khá lâu —
                // che mờ + báo rõ đang chạy để khỏi tưởng app treo.
                Color(nsColor: .textBackgroundColor).opacity(0.6)
                ProgressView("Translating…")
                    .controlSize(.small)
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // ── Thanh dưới: QR + số ký tự + Copy ─────────────────────────────────
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !result.qrCodes.isEmpty {
                ForEach(result.qrCodes, id: \.self) { code in
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode").foregroundStyle(.secondary)
                        if let url = URL(string: code.trimmingCharacters(in: .whitespacesAndNewlines)),
                           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                            Link(code, destination: url).lineLimit(1).truncationMode(.middle)
                        } else {
                            Text(code).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button("Copy") { copy(code) }
                            .buttonStyle(.borderless)
                    }
                    .font(.callout)
                }
                Divider()
            }

            HStack(spacing: 12) {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                } else {
                    Text("\(shown.count) characters · \(wordCount(shown)) words")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button { copy(shown) } label: {
                    Label(copied ? "Copied" : "Copy text",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(width: 92)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(shown.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // ── Việc ─────────────────────────────────────────────────────────────
    private func translate() {
        guard !busy else { return }
        error = nil
        busy = true
        let source = TranslationService.detectSource(of: text)
        let next = TranslationSession.Configuration(
            source: source, target: Locale.Language(identifier: target))
        // Cùng cặp ngôn ngữ với lần trước → modifier không thấy "đổi" nên phải
        // invalidate() để nó chạy lại; khác cặp thì gán config mới.
        if var current = config, current.source == next.source, current.target == next.target {
            current.invalidate()
            config = current
        } else {
            config = next
        }
    }

    private func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            copied = false
        }
    }

    private func installKeyMonitor() {
        // ⌘C khi chưa bôi đen đoạn chữ nào → copy toàn bộ văn bản đang xem.
        // Nếu đã bôi đen thì trả event để TextEditor tự copy đúng đoạn chọn.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let win = windowBox.window, event.window === win,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "c" else { return event }
            if let tv = win.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
                return event
            }
            // Vùng chỉ có mã QR thì chép nội dung mã.
            let blank = shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let all = blank ? result.qrCodes.joined(separator: "\n") : shown
            guard !all.isEmpty else { return event }
            copy(all)
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }

    private func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }
}

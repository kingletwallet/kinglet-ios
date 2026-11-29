import CoreImage.CIFilterBuiltins
import KingletKit
import SwiftUI

/// The unsigned PSBT as an animated QR code for the signer's camera, `ur:crypto-psbt` for
/// SeedSigner or BBQr for Coldcard, and from here the way on to scanning its answer.
struct AnimatedQRView: View {
    let draft: PSBTDraft
    /// Closes the send sheet: Close before sending, Done after.
    let onClose: () -> Void
    @Environment(WalletStore.self) private var wallet
    @State private var scanning = false
    /// High by default: the fewest frames, so the signer reads the transaction fastest.
    @State private var density = Density.high
    /// Remembered per seed, since a seed lives on one signer.
    @AppStorage private var code: Code
    @State private var part = ""
    @State private var problem: LocalizedStringResource?

    init(draft: PSBTDraft, onClose: @escaping () -> Void, fingerprint: String?) {
        self.draft = draft
        self.onClose = onClose
        _code = AppStorage(wrappedValue: .ur, "signerCode.\(fingerprint ?? "")") // verbatim
    }

    enum Code: String, CaseIterable, Identifiable {
        case ur, bbqr
        var id: Self { self }
        var title: LocalizedStringResource {
            switch self {
            case .ur: "UR"
            case .bbqr: "BBQr"
            }
        }
    }

    enum Density: String, CaseIterable, Identifiable {
        case low = "Low", medium = "Medium", high = "High"
        var id: Self { self }
        var title: LocalizedStringResource {
            switch self {
            case .low: "Low"
            case .medium: "Medium"
            case .high: "High"
            }
        }
        /// SeedSigner's own fragment sizes for the same density.
        var fragmentLength: Int {
            switch self {
            case .low: QRTransport.fragmentSizes.low
            case .medium: QRTransport.fragmentSizes.medium
            case .high: QRTransport.fragmentSizes.high
            }
        }
        /// Characters per BBQr code for the same density.
        var bbqrCapacity: Int {
            switch self {
            case .low: BBQr.capacity.low
            case .medium: BBQr.capacity.medium
            case .high: BBQr.capacity.high
            }
        }
    }

    var body: some View {
        // Scrolls only when the summary does not fit; the code stays at the top.
        ScrollView {
        VStack(spacing: 20) {
            // Which seed to load on the signer, before it scans.
            if !wallet.isDemo, let fingerprint = wallet.descriptors?.fingerprint {
                Label {
                    Text("Sign with seed \(Text(fingerprint).monospaced())")
                } icon: {
                    Image(systemName: "key")
                }
                .font(.subheadline)
            }
            VStack(spacing: 6) {
                Picker("Code", selection: $code) {
                    ForEach(Code.allCases) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                Text("SeedSigner reads UR, Coldcard reads BBQr.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 6) {
                Picker("Density", selection: $density) {
                    ForEach(Density.allCases) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                // Next to the picker it is about.
                Text("If your signer does not pick up the code, try a lower density.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.warning)
            } else if let image = QRImage.make(part) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
                    .background(.white)
                    .accessibilityLabel("Animated QR code with the unsigned transaction")
            }
            // What the signer asks you to verify, kept in sight while it does.
            VStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.recipientIsOwn ? "To your own wallet" : "To")
                    AddressText(address: draft.recipient, style: .subheadline, color: UIColor(.secondaryText))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PaymentRows(draft: draft)
            }
            .font(.subheadline)
            if wallet.isDemo {
                // The demo has no signer and never sends: the flow ends at the code.
                Text("In the demo the flow ends here. With a real wallet, your signer scans this code, you approve on the signer, and Kinglet scans the signed transaction back, checks every signature and sends it.")
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        }
        .safeAreaInset(edge: .bottom) {
            if wallet.isDemo {
                FlowButtonBar(title: "Done", action: onClose)
            } else {
                FlowButtonBar(title: "Signed? Scan it", systemImage: "qrcode.viewfinder") { scanning = true }
            }
        }
        .navigationDestination(isPresented: $scanning) {
            SignedScanView(draft: draft, onDone: onClose, onCancel: onClose)
        }
        .navigationTitle("Sign")
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Close", action: onClose)
            }
        }
        .task(id: "\(code.rawValue)-\(density.rawValue)") { await animate() }
    }

    /// Cycles through the parts until the view goes away or the code or density changes.
    private func animate() async {
        do {
            if code == .bbqr {
                let frames = try BBQr.frames(fileType: "P", data: draft.psbt, maxChars: density.bbqrCapacity)
                problem = nil
                for frame in (0...).lazy.map({ frames[$0 % frames.count] }) {
                    part = frame
                    // One code needs no animation.
                    guard frames.count > 1 else { return }
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            let encoder = try QRTransport.encoder(for: draft.psbt, maxFragmentLen: density.fragmentLength)
            while !Task.isCancelled {
                part = encoder.nextPart().uppercased()
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch is CancellationError {
        } catch {
            problem = "Could not make the code (\(String(describing: error)))."
        }
    }
}

enum QRImage {
    static let context = CIContext()

    static func make(_ text: String) -> UIImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage,
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

#if DEBUG
#Preview("Animated QR") {
    WithPreviewDraft { draft in
        NavigationStack { AnimatedQRView(draft: draft, onClose: {}, fingerprint: nil) }
    }
    .previewing(.funded)
}
#endif

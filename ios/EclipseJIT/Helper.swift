import Foundation
import StikJIT

@objc(EclipseJITRequest)
final class EclipseJITRequest: NSObject, NSExtensionRequestHandling {
    private static let work = DispatchQueue(label: "org.eclipseios.jit")

    func beginRequest(with context: NSExtensionContext) {
        guard let item = context.inputItems.first as? NSExtensionItem,
              let operation = item.userInfo?["operation"] as? String,
              let data = item.userInfo?["pairing"] as? Data,
              let pid = (item.userInfo?["pid"] as? NSNumber)?.int32Value, pid > 1 else {
            context.cancelRequest(withError: CocoaError(.fileReadCorruptFile))
            return
        }
        Self.work.async {
            let reply = NSExtensionItem()
            do {
                try Self.run(operation, data, pid)
                reply.userInfo = ["success": true]
            } catch {
                reply.userInfo = ["error": error.localizedDescription]
            }
            DispatchQueue.main.async {
                context.completeRequest(returningItems: [reply], completionHandler: nil)
            }
        }
    }

    private static func run(_ operation: String, _ data: Data, _ pid: Int32) throws {
        let fm = FileManager.default
        let folder = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Caches/EclipseDDI", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = DDIPaths.default(in: folder)
        if operation == "reset" {
            try StikJIT.resetCachedDDI(at: paths)
            return
        }
        guard !data.isEmpty, data.count <= 1048576 else { throw CocoaError(.fileReadCorruptFile) }
        let file = fm.temporaryDirectory.appendingPathComponent("eclipse-pairing.plist")
        defer { try? fm.removeItem(at: file) }
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        if operation == "prepare" {
            switch StikJIT.prepareDevice(pairingFile: file, paths: paths) {
            case .ready: return
            case .unreachable(let reason), .preparationFailed(let reason):
                throw NSError(domain: "StikJIT", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
            @unknown default: throw CocoaError(.featureUnsupported)
            }
        }
        guard operation == "enable" else { throw CocoaError(.featureUnsupported) }
        try StikJIT.enableJIT(targetPID: pid, pairingFile: file, ddiPaths: paths, script: .universal)
    }
}

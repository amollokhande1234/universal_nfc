import CoreNFC
import Flutter
import UIKit

/// Thin bridge between Dart and Core NFC. It only opens and closes the scan
/// sheet and moves bytes; all tag logic is in Dart.
///
/// iOS reads tags only inside a user-started session (the system "Ready to
/// scan" sheet), so Dart starts a session, gets "tagConnected", reads or writes
/// with raw MIFARE (NTAG / Ultralight) commands, then ends the session.
public class UniversalNfcPlugin: NSObject, FlutterPlugin, NFCTagReaderSessionDelegate {
    private let channel: FlutterMethodChannel
    private var session: NFCTagReaderSession?
    private var mifare: NFCMiFareTag?
    private var tagUid: Data?

    init(channel: FlutterMethodChannel) {
        self.channel = channel
        super.init()
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "universal_nfc/ios", binaryMessenger: registrar.messenger())
        let instance = UniversalNfcPlugin(channel: channel)
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    // MARK: calls from Dart

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "nfcAvailable":
            result(NFCTagReaderSession.readingAvailable)

        case "beginSession":
            let args = call.arguments as? [String: Any]
            result(beginSession(message: args?["message"] as? String))

        case "endSession":
            let args = call.arguments as? [String: Any]
            endSession(message: args?["message"] as? String, error: args?["error"] as? String)
            result(true)

        case "uid":
            if let uid = tagUid {
                result(FlutterStandardTypedData(bytes: uid))
            } else {
                result(nil)
            }

        case "transceive":
            guard
                let args = call.arguments as? [String: Any],
                let typed = args["data"] as? FlutterStandardTypedData,
                let tag = mifare
            else {
                result(nil)
                return
            }
            tag.sendMiFareCommand(commandPacket: typed.data) { data, error in
                DispatchQueue.main.async {
                    if error != nil {
                        result(nil)
                    } else {
                        result(FlutterStandardTypedData(bytes: data))
                    }
                }
            }

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: session

    private func beginSession(message: String?) -> Bool {
        guard NFCTagReaderSession.readingAvailable else { return false }
        if session != nil { return true }
        guard let s = NFCTagReaderSession(pollingOption: [.iso14443], delegate: self, queue: nil) else {
            return false
        }
        s.alertMessage = message ?? "Hold your iPhone near the tag."
        session = s
        s.begin()
        return true
    }

    private func endSession(message: String?, error: String?) {
        guard let s = session else { return }
        session = nil
        mifare = nil
        tagUid = nil
        if let error = error {
            s.invalidate(errorMessage: error)
        } else {
            if let message = message { s.alertMessage = message }
            s.invalidate()
        }
    }

    // MARK: NFCTagReaderSessionDelegate

    public func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    public func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        let code = (error as? NFCReaderError)?.code
        let cancelled = code == .readerSessionInvalidationErrorUserCanceled
        DispatchQueue.main.async {
            self.session = nil
            self.mifare = nil
            self.tagUid = nil
            self.channel.invokeMethod(
                "sessionEnded",
                arguments: ["error": error.localizedDescription, "cancelled": cancelled]
            )
        }
    }

    public func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        var found: NFCMiFareTag?
        for tag in tags {
            if case .miFare(let m) = tag {
                found = m
                break
            }
        }
        guard let tag = found else {
            session.invalidate(errorMessage: "This kind of tag is not supported.")
            return
        }
        session.connect(to: .miFare(tag)) { [weak self] error in
            guard let self = self else { return }
            if error != nil {
                session.invalidate(errorMessage: "Could not connect to the tag.")
                return
            }
            self.mifare = tag
            self.tagUid = tag.identifier
            DispatchQueue.main.async {
                self.channel.invokeMethod(
                    "tagConnected",
                    arguments: ["uid": FlutterStandardTypedData(bytes: tag.identifier)]
                )
            }
        }
    }
}

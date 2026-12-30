import Foundation

public enum LocalFailure: LocalizedError, Equatable {
    case keychain, storage, invalidInput, missingAgent, missingChat, busy, model, interrupted
    case recoveryKey, invalidChange, wrongAccount, syncUnavailable, denied, remoteReset, syncLimited

    public var errorDescription: String? {
        switch self {
        case .keychain: "Unlock this device and try accessing Keychain again."
        case .storage: "Couldn’t save or open local data. Check free space and try again."
        case .invalidInput: "Enter nonempty text within the size limit."
        case .missingAgent: "This agent is unavailable on this device."
        case .missingChat: "This chat is unavailable on this device."
        case .busy: "Stop the current response before continuing."
        case .model: "Connect ChatGPT and choose an available model."
        case .interrupted: "The response was interrupted. Check your connection or ChatGPT usage and try again."
        case .recoveryKey: "Enter the recovery code shown on a connected device."
        case .invalidChange: "Couldn’t verify synced data. Your local changes are safe."
        case .wrongAccount: "This agent belongs to another Sloppy account."
        case .syncUnavailable: "Sloppy sync is unavailable. Changes are saved here and will retry automatically."
        case .syncLimited: "Sloppy sync reached a request or storage limit. Changes are still saved on this device."
        case .denied: "Sign in to Sloppy again or check this device’s access."
        case .remoteReset: "The cloud copy changed. Reconnect using the latest recovery code."
        }
    }
}

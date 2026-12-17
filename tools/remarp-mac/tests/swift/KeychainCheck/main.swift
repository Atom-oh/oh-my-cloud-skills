// Run by scripts/keychain-check.sh against a temporary keychain with synthetic items (CI only).
// Usage: keychain-check load|save|delete <host> [token] [--interactive] [--start-disallowed]
// Prints the outcome and whether the process-wide interaction setting is what it was before.
import Foundation
import Security

func interactionAllowed() -> Bool {
    var allowed: DarwinBoolean = false
    _ = SecKeychainGetUserInteractionAllowed(&allowed)
    return allowed.boolValue
}

func describe(_ read: KeychainRead) -> String {
    switch read {
    case .found(let token): return "found:\(token)"
    case .missing: return "missing"
    case .unavailable(let status): return "unavailable:\(status)"
    }
}

let args = CommandLine.arguments
guard args.count >= 3 else { exit(2) }
let host = args[2]
let interactive = args.contains("--interactive")
if args.contains("--start-disallowed") { _ = SecKeychainSetUserInteractionAllowed(false) }
let before = interactionAllowed()
let outcome: String
switch args[1] {
case "load":
    outcome = describe(KeychainStore.load(host: host, interactive: interactive))
case "save":
    guard args.count >= 4 else { exit(2) }
    do {
        try KeychainStore.save(args[3], host: host, interactive: interactive)
        outcome = "saved"
    } catch let error as KeychainError {
        outcome = "refused:\(error.status)"
    } catch {
        outcome = "error"
    }
case "delete":
    outcome = KeychainStore.delete(host: host, interactive: interactive) ? "deleted" : "kept"
default:
    exit(2)
}
print("\(outcome) interaction:\(interactionAllowed() == before ? "restored" : "changed")")

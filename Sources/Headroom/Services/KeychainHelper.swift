import CryptoKit
import Foundation

public enum KeychainHelper {
    public static func expandTilde(_ path: String) -> String {
        if path == "~" {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        if path.hasPrefix("~/") {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return (home as NSString).appendingPathComponent(String(path.dropFirst(2)))
        }
        return path
    }

    /// Computes Claude Code's macOS Keychain service name for a given CLAUDE_CONFIG_DIR.
    /// Default `~/.claude` uses `"Claude Code-credentials"`; custom config dirs append `"-<sha256(path)[:8]>"`.
    public static func claudeKeychainServiceNames(forConfigDir rawPath: String) -> [String] {
        let expanded = expandTilde(rawPath)
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let defaultDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude").standardizedFileURL.path

        let hash = sha256Prefix8(standardized)
        let hashedService = "Claude Code-credentials-\(hash)"

        if standardized == defaultDir {
            return ["Claude Code-credentials", hashedService]
        }
        return [hashedService]
    }

    public static func sha256Prefix8(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(8).description
    }

    public static func claudeCredentialsExist(forConfigDir rawPath: String) -> Bool {
        let expanded = expandTilde(rawPath)
        let credFile = (expanded as NSString).appendingPathComponent(".credentials.json")
        if FileManager.default.fileExists(atPath: credFile) {
            return true
        }
        for service in claudeKeychainServiceNames(forConfigDir: rawPath) {
            if genericPasswordExists(service: service) {
                return true
            }
        }
        return false
    }

    public static func genericPasswordExists(service: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", service]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Reads a generic password via `/usr/bin/security` (Apple-signed, avoids repeated Keychain ACL prompts for CLI-created items).
    public static func readGenericPassword(service: String) -> String? {        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", service, "-w"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        } catch {
            return nil
        }
    }

    /// Stores (or replaces) a generic password in the login Keychain.
    @discardableResult
    public static func saveGenericPassword(service: String, account: String = "headroom", value: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["add-generic-password", "-U", "-s", service, "-a", account, "-w", value]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
}

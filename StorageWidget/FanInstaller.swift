import CryptoKit
import Foundation
import Security

// Only installation and removal request administrator approval. The installed
// service and its launch configuration are root-owned, outside the writable app.
enum FanAuthorization {
    static let appPath = "/Applications/SenseArc.app"
    static let embedded = appPath + "/Contents/Helpers/SenseArcFan"
    static let installed = "/Library/PrivilegedHelperTools/" + FanService.name
    static let plist = "/Library/LaunchDaemons/" + FanService.name + ".plist"
    static var present: Bool { FileManager.default.fileExists(atPath: installed) }

    static func validatesBundle(_ bundle: SecStaticCode) -> Bool {
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(bundle, flags, nil) == errSecSuccess
    }

    static func codeHash(_ code: SecStaticCode) throws -> String {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              hash.count == 20 else { throw FanStop.refused }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    static func helperHash() throws -> String {
        var code: SecStaticCode?
        let url = URL(fileURLWithPath: embedded)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code, validatesBundle(code) else { throw FanStop.refused }
        return try codeHash(code)
    }

    static func configuration(appHash: String, uid: uid_t) throws -> Data {
        guard uid > 0, FanService.requirement(for: appHash) != nil else { throw FanStop.refused }
        let values: [String: Any] = [
            "Label": FanService.name,
            "ProgramArguments": [installed, "--serve", appHash, String(uid)],
            "MachServices": [FanService.name: true],
            "AssociatedBundleIdentifiers": ["local.desktop.StorageWidget"],
            // Allow the release-only watchdog to survive the service crashing.
            "AbandonProcessGroup": true,
            "ProcessType": "Background"
        ]
        return try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }

    static func script(removing: Bool) throws -> String {
        guard Bundle.main.bundleURL.path == appPath else { throw FanStop.unsupported }
        let url = URL(fileURLWithPath: embedded)
        let file = try Data(contentsOf: url)
        var code: SecCode?
        var bundle: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &bundle) == errSecSuccess, let bundle,
              validatesBundle(bundle), try Data(contentsOf: url) == file else { throw FanStop.refused }
        let prompt = removing
            ? "SenseArc wants to remove its fan control helper."
            : "SenseArc wants to install its fan control helper for this account."
        let service = "system/\(FanService.name)"
        // All paths are fixed. Only digests and a base64-encoded plist vary.
        var command = """
        set -eu
        umask 077
        test ! -L \(installed)
        test ! -L \(plist)
        stop_service() {
            if /bin/launchctl print \(service) >/dev/null 2>&1; then
                /bin/launchctl bootout \(service)
            fi
        }
        """
        if removing {
            command += """

            stop_service
            /bin/rm -f \(plist) \(installed)
            """
        } else {
            let digest = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
            let registration = try configuration(appHash: codeHash(bundle), uid: getuid()).base64EncodedString()
            command += """

            dir=$(/usr/bin/mktemp -d /private/var/run/SenseArc.XXXXXXXX)
            cd "$dir"
            trap '/bin/rm -f ./fan ./service.plist; /bin/rmdir "$dir"' EXIT
            /bin/cat \(embedded) > ./fan
            test "$(/usr/bin/openssl dgst -sha256 < ./fan)" = "\(digest)"
            /bin/chmod 500 ./fan
            /usr/bin/codesign --verify --strict --all-architectures ./fan
            /bin/echo '\(registration)' | /usr/bin/base64 -D > ./service.plist
            /usr/bin/plutil -lint ./service.plist >/dev/null
            /bin/mkdir -p /Library/PrivilegedHelperTools
            stop_service
            /usr/bin/install -o root -g wheel -m 755 ./fan \(installed)
            /usr/bin/install -o root -g wheel -m 644 ./service.plist \(plist)
            /bin/launchctl bootstrap system \(plist)
            """
        }
        let escaped = command.replacingOccurrences(of: "\"", with: "\\\"")
        return """
        do shell script "\(escaped)" with prompt "\(prompt)" with administrator privileges
        """
    }
}

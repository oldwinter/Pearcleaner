//
//  CodesignCheck.swift
//
//  Created by Erik Berglund on 2018-10-01.
//  Copyright © 2018 Erik Berglund. All rights reserved.
//

import Foundation
import Security

let kSecCSDefaultFlags = 0

enum CodesignCheckError: Error {
    case message(String)
}

struct CodesignCheck {

    static let expectedClientIdentifier = "com.alienator88.Pearcleaner"

    // MARK: - Compare Functions

    /// Pure certificate/identifier check so unit tests can exercise the empty-cert
    /// and identifier boundaries without requiring live signed Mach-O processes.
    public static func signingIdentityMatches(
        selfCerts: [Data],
        clientCerts: [Data],
        clientIdentifier: String?,
        expectedIdentifier: String = expectedClientIdentifier
    ) -> Bool {
        guard !selfCerts.isEmpty, !clientCerts.isEmpty, selfCerts == clientCerts else {
            return false
        }
        guard let clientIdentifier, clientIdentifier == expectedIdentifier else {
            return false
        }
        return true
    }

    public static func codeSigningMatches(connection: NSXPCConnection) throws -> Bool {
        guard let tokenValue = connection.value(forKey: "auditToken") as? NSValue else {
            return false
        }
        var auditToken = audit_token_t()
        tokenValue.getValue(&auditToken)
        return try codeSigningMatches(auditToken: auditToken)
    }

    public static func codeSigningMatches(auditToken: audit_token_t) throws -> Bool {
        var tokenCopy = auditToken
        let tokenData = Data(bytes: &tokenCopy, count: MemoryLayout<audit_token_t>.size)
        guard let clientCode = try secCode(forAuditToken: tokenData) else { return false }
        return try validateClientCode(clientCode)
    }

    public static func codeSigningMatches(pid: pid_t) throws -> Bool {
        guard let clientCode = try secCode(forPID: pid) else { return false }
        return try validateClientCode(clientCode)
    }

    // MARK: - Public Functions

    public static func codeSigningCertificatesForSelf() throws -> [SecCertificate] {
        guard let secStaticCode = try secStaticCodeSelf() else { return [] }
        return try codeSigningCertificates(forStaticCode: secStaticCode)
    }

    public static func codeSigningCertificates(forPID pid: pid_t) throws -> [SecCertificate] {
        guard let secStaticCode = try secStaticCode(forPID: pid) else { return [] }
        return try codeSigningCertificates(forStaticCode: secStaticCode)
    }

    public static func codeSigningCertificates(forURL url: URL) throws -> [SecCertificate] {
        guard let secStaticCode = try secStaticCode(forURL: url) else { return [] }
        return try codeSigningCertificates(forStaticCode: secStaticCode)
    }

    // MARK: - Private Functions

    private static func validateClientCode(_ clientCode: SecCode) throws -> Bool {
        // Validate live dynamic process integrity first (prevents modified/injected processes).
        try executeSecFunction { SecCodeCheckValidity(clientCode, SecCSFlags(rawValue: 0), nil) }

        guard let clientStatic = try secStaticCode(forSecCode: clientCode),
              let selfStatic = try secStaticCodeSelf(),
              let clientInfo = try secCodeInfo(forStaticCode: clientStatic),
              let selfInfo = try secCodeInfo(forStaticCode: selfStatic) else {
            return false
        }

        let selfCerts = (selfInfo[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
        let clientCerts = (clientInfo[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
        let clientIdentifier = clientInfo[kSecCodeInfoIdentifier as String] as? String

        return signingIdentityMatches(
            selfCerts: selfCerts,
            clientCerts: clientCerts,
            clientIdentifier: clientIdentifier
        )
    }

    private static func executeSecFunction(_ secFunction: () -> (OSStatus) ) throws {
        let osStatus = secFunction()
        guard osStatus == errSecSuccess else {
            throw CodesignCheckError.message(String(describing: SecCopyErrorMessageString(osStatus, nil)))
        }
    }

    private static func secStaticCodeSelf() throws -> SecStaticCode? {
        var secCodeSelf: SecCode?
        try executeSecFunction { SecCodeCopySelf(SecCSFlags(rawValue: 0), &secCodeSelf) }
        guard let secCode = secCodeSelf else {
            throw CodesignCheckError.message("SecCode returned empty from SecCodeCopySelf")
        }
        return try secStaticCode(forSecCode: secCode)
    }

    private static func secCode(forAuditToken auditToken: Data) throws -> SecCode? {
        var secCodeAudit: SecCode?
        try executeSecFunction {
            SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: auditToken] as CFDictionary, [], &secCodeAudit)
        }
        guard let secCode = secCodeAudit else {
            throw CodesignCheckError.message("SecCode returned empty from SecCodeCopyGuestWithAttributes(audit)")
        }
        return secCode
    }

    private static func secCode(forPID pid: pid_t) throws -> SecCode? {
        var secCodePID: SecCode?
        try executeSecFunction { SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &secCodePID) }
        guard let secCode = secCodePID else {
            throw CodesignCheckError.message("SecCode returned empty from SecCodeCopyGuestWithAttributes(pid)")
        }
        return secCode
    }

    private static func secStaticCode(forPID pid: pid_t) throws -> SecStaticCode? {
        guard let secCode = try secCode(forPID: pid) else { return nil }
        return try secStaticCode(forSecCode: secCode)
    }

    private static func secStaticCode(forURL url: URL) throws -> SecStaticCode? {
        var secStaticCodePath: SecStaticCode?
        try executeSecFunction { SecStaticCodeCreateWithPath(url as CFURL, [], &secStaticCodePath) }
        guard let secStaticCode = secStaticCodePath else {
            throw CodesignCheckError.message("SecStaticCode returned empty from SecStaticCodeCreateWithPath")
        }
        return secStaticCode
    }

    private static func secStaticCode(forSecCode secCode: SecCode) throws -> SecStaticCode? {
        var secStaticCodeCopy: SecStaticCode?
        try executeSecFunction { SecCodeCopyStaticCode(secCode, [], &secStaticCodeCopy) }
        guard let secStaticCode = secStaticCodeCopy else {
            throw CodesignCheckError.message("SecStaticCode returned empty from SecCodeCopyStaticCode")
        }
        return secStaticCode
    }

    private static func isValid(secStaticCode: SecStaticCode) throws {
        try executeSecFunction { SecStaticCodeCheckValidity(secStaticCode, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil) }
    }

    private static func secCodeInfo(forStaticCode secStaticCode: SecStaticCode) throws -> [String: Any]? {
        try isValid(secStaticCode: secStaticCode)
        var secCodeInfoCFDict:  CFDictionary?
        try executeSecFunction { SecCodeCopySigningInformation(secStaticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &secCodeInfoCFDict) }
        guard let secCodeInfo = secCodeInfoCFDict as? [String: Any] else {
            throw CodesignCheckError.message("CFDictionary returned empty from SecCodeCopySigningInformation")
        }
        return secCodeInfo
    }

    private static func codeSigningCertificates(forStaticCode secStaticCode: SecStaticCode) throws -> [SecCertificate] {
        guard
            let secCodeInfo = try secCodeInfo(forStaticCode: secStaticCode),
            let secCertificates = secCodeInfo[kSecCodeInfoCertificates as String] as? [SecCertificate] else { return [] }
        return secCertificates
    }
}

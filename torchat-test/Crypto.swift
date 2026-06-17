//
//  Crypto.swift
//  torchat-test
//
//  Matching school-tor's cryptographic primitives:
//   - AES-128-CBC with PKCS7 padding, fresh 16-byte random IV per call,
//     output = IV || ciphertext.
//   - RSA-2048 OAEP-SHA1 (pycryptodome's `PKCS1_OAEP.new(pub)` default),
//     used solely to encrypt the ephemeral 16-byte AES setup_key per hop.
//

import Foundation
import CommonCrypto
import Security

enum CryptoError: Error, LocalizedError {
    case aesFailed(Int32)
    case rsaImportFailed(String)
    case rsaEncryptFailed(String)
    case pemMalformed
    case derMalformed

    var errorDescription: String? {
        switch self {
        case .aesFailed(let s): return "AES operation failed (status \(s))"
        case .rsaImportFailed(let m): return "RSA key import failed: \(m)"
        case .rsaEncryptFailed(let m): return "RSA encryption failed: \(m)"
        case .pemMalformed: return "Malformed PEM input"
        case .derMalformed: return "Malformed DER input"
        }
    }
}

nonisolated enum AESCrypto {
    /// AES-128-CBC encrypt with PKCS7 padding. Returns IV || ciphertext.
    static func encrypt(key: Data, plaintext: Data) throws -> Data {
        precondition(key.count == 16, "AES-128 requires 16-byte key")
        var iv = Data(count: kCCBlockSizeAES128)
        let ivStatus = iv.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, kCCBlockSizeAES128, $0.baseAddress!)
        }
        guard ivStatus == errSecSuccess else { throw CryptoError.aesFailed(ivStatus) }

        let ciphertext = try cccrypt(
            operation: CCOperation(kCCEncrypt),
            key: key,
            iv: iv,
            input: plaintext
        )
        return iv + ciphertext
    }

    /// AES-128-CBC decrypt. Expects `IV || ciphertext`, returns the plaintext.
    static func decrypt(key: Data, ciphertext: Data) throws -> Data {
        precondition(key.count == 16, "AES-128 requires 16-byte key")
        guard ciphertext.count >= kCCBlockSizeAES128 else { throw CryptoError.aesFailed(-1) }
        let iv = ciphertext.prefix(kCCBlockSizeAES128)
        let body = ciphertext.dropFirst(kCCBlockSizeAES128)
        return try cccrypt(
            operation: CCOperation(kCCDecrypt),
            key: key,
            iv: iv,
            input: body
        )
    }

    private static func cccrypt<K: DataProtocol, I: DataProtocol, P: DataProtocol>(
        operation: CCOperation,
        key: K,
        iv: I,
        input: P
    ) throws -> Data {
        let inputData = Data(input)
        let outputCapacity = inputData.count + kCCBlockSizeAES128
        var output = Data(count: outputCapacity)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outPtr in
            inputData.withUnsafeBytes { inPtr in
                Data(key).withUnsafeBytes { keyPtr in
                    Data(iv).withUnsafeBytes { ivPtr in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, kCCKeySizeAES128,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, inputData.count,
                            outPtr.baseAddress, outputCapacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw CryptoError.aesFailed(status) }
        output.removeSubrange(moved..<output.count)
        return output
    }
}

nonisolated enum RSACrypto {
    /// Encrypt `plaintext` (≤ 214 bytes for a 2048-bit key) with RSA-OAEP-SHA1
    /// under the public key read from `pemString`. The PEM may be either an
    /// X.509 SubjectPublicKeyInfo (`-----BEGIN PUBLIC KEY-----`) or PKCS#1
    /// RSAPublicKey (`-----BEGIN RSA PUBLIC KEY-----`); school-tor uses the
    /// former, so this is the common case.
    static func encryptOAEP(pem pemString: String, plaintext: Data) throws -> Data {
        let key = try importPublicKey(pem: pemString)
        var error: Unmanaged<CFError>?
        guard let cipher = SecKeyCreateEncryptedData(
            key,
            .rsaEncryptionOAEPSHA1,
            plaintext as CFData,
            &error
        ) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw CryptoError.rsaEncryptFailed(msg)
        }
        return cipher as Data
    }

    private static func importPublicKey(pem: String) throws -> SecKey {
        let der = try derFromPEM(pem)
        let pkcs1: Data
        if pem.contains("BEGIN RSA PUBLIC KEY") {
            // Already PKCS#1 RSAPublicKey.
            pkcs1 = der
        } else {
            // X.509 SubjectPublicKeyInfo — extract the inner PKCS#1 blob.
            pkcs1 = try pkcs1FromSPKI(der)
        }

        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 2048
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &error) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw CryptoError.rsaImportFailed(msg)
        }
        return key
    }

    private static func derFromPEM(_ pem: String) throws -> Data {
        let lines = pem.split(whereSeparator: { $0.isNewline })
        let body = lines.filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: body) else { throw CryptoError.pemMalformed }
        return der
    }

    /// Walk the SPKI SEQUENCE and pull out the PKCS#1 RSAPublicKey embedded
    /// inside the trailing BIT STRING.
    /// SPKI shape:
    ///   SEQUENCE {
    ///     SEQUENCE { OID rsaEncryption, NULL }      -- AlgorithmIdentifier
    ///     BIT STRING { SEQUENCE { INTEGER n, INTEGER e } }
    ///   }
    private static func pkcs1FromSPKI(_ der: Data) throws -> Data {
        var p = DERParser(der)
        let outer = try p.readTLV(expecting: 0x30)
        var inner = DERParser(outer)
        _ = try inner.readTLV(expecting: 0x30) // skip AlgorithmIdentifier
        let bitString = try inner.readTLV(expecting: 0x03)
        // BIT STRING leading byte is the count of unused bits — drop it.
        guard let first = bitString.first, first == 0x00 else { throw CryptoError.derMalformed }
        return bitString.dropFirst()
    }
}

// MARK: - Minimal ASN.1 DER parser (only what we need)

private struct DERParser {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    /// Read one TLV element; return its contents (V) on success.
    /// If `expecting` is non-nil and the tag differs, throws.
    mutating func readTLV(expecting expectedTag: UInt8? = nil) throws -> Data {
        guard offset < data.endIndex else { throw CryptoError.derMalformed }
        let tag = data[offset]; offset += 1
        if let expectedTag, tag != expectedTag { throw CryptoError.derMalformed }
        let length = try readLength()
        guard offset + length <= data.endIndex else { throw CryptoError.derMalformed }
        let contents = data.subdata(in: offset..<(offset + length))
        offset += length
        return contents
    }

    private mutating func readLength() throws -> Int {
        guard offset < data.endIndex else { throw CryptoError.derMalformed }
        let first = data[offset]; offset += 1
        if first < 0x80 { return Int(first) }
        let count = Int(first & 0x7F)
        guard count > 0, count <= 4, offset + count <= data.endIndex else {
            throw CryptoError.derMalformed
        }
        var length = 0
        for _ in 0..<count {
            length = (length << 8) | Int(data[offset])
            offset += 1
        }
        return length
    }
}

// MARK: - Convenience random helpers

nonisolated enum SecureRandom {
    static func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        _ = data.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!)
        }
        return data
    }
}

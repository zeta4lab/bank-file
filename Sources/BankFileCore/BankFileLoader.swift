import Foundation

/// High-level entry point for inspecting and loading encrypted or unencrypted bank `.xlsx` files.
public enum BankFileLoader {
    /// Inspects file size and encryption metadata without decrypting contents or needing a password.
    public static func inspect(url: URL) throws -> FileInspection {
        let data = try readFileData(at: url)
        let encryption = try MSOffCryptoDecryptor.inspect(data)
        return FileInspection(
            fileName: url.lastPathComponent,
            fileSizeBytes: data.count,
            encryption: encryption
        )
    }

    /// Loads, decrypts (if encrypted), parses, and normalizes an `.xlsx` file from disk.
    /// Zeroes decrypted plaintext bytes in memory before returning.
    public static func load(
        url: URL,
        password: String? = nil,
        bankHint: BankKind? = nil
    ) throws -> BankDocument {
        let rawData = try readFileData(at: url)
        return try load(
            data: rawData,
            fileName: url.lastPathComponent,
            password: password,
            bankHint: bankHint
        )
    }

    /// Loads, decrypts (if encrypted), parses, and normalizes an `.xlsx` file from in-memory bytes.
    public static func load(
        data: Data,
        fileName: String,
        password: String? = nil,
        bankHint: BankKind? = nil
    ) throws -> BankDocument {
        guard data.count <= AppMetadata.maxFileBytes else {
            throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
        }

        var decryptResult = try MSOffCryptoDecryptor.decrypt(data, password: password)
        defer { SecureBytes.zero(&decryptResult.plaintextZip) }

        let sheets = try XLSXParser.parseWorkbook(zipData: decryptResult.plaintextZip)
        let primarySheet = sheets[0]
        let normalized = BankNormalizer.normalize(sheet: primarySheet, bankHint: bankHint)
        let summary = BankSummary.compute(from: normalized.transactions)

        return BankDocument(
            bank: normalized.bank,
            fileName: fileName,
            sheetName: primarySheet.name,
            encryption: decryptResult.encryption,
            account: normalized.account,
            headers: normalized.headers,
            summary: summary,
            transactions: normalized.transactions,
            rawSheets: sheets,
            unresolvedRows: normalized.unresolvedRows
        )
    }

    private static func readFileData(at url: URL) throws -> Data {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw BankFileError.fileNotFound(url.path)
        }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > AppMetadata.maxFileBytes
        {
            throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
        }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= AppMetadata.maxFileBytes else {
                throw BankFileError.fileTooLarge(limitBytes: AppMetadata.maxFileBytes)
            }
            return data
        } catch let err as BankFileError {
            throw err
        } catch {
            throw BankFileError.corruptFile(error.localizedDescription)
        }
    }
}

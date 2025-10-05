//
//  URL+Size.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//
import Foundation

extension URL {
    /// Heavy disk walk. Call off-main.
    func size() -> Int64 {
        guard self.isFileURL else { return 0 }

        let fm = FileManager.default
        var isDir: ObjCBool = false

        guard fm.fileExists(atPath: self.path, isDirectory: &isDir) else { return 0 }

        // Fast path: single file
        if !isDir.boolValue {
            do {
                let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
                let values = try self.resourceValues(forKeys: keys)
                if let alloc = values.totalFileAllocatedSize ?? values.fileAllocatedSize { return Int64(alloc) }
                if let size = values.fileSize { return Int64(size) }
                let attrs = try fm.attributesOfItem(atPath: self.path)
                return (attrs[.size] as? NSNumber)?.int64Value ?? 0
            } catch {
                return 0
            }
        }

        // Directory: enumerate and sum regular files, skip symlinks
        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
        ]
        let options: FileManager.DirectoryEnumerationOptions = [
            .skipsHiddenFiles
        ]
        guard
            let enumerator = fm.enumerator(
                at: self,
                includingPropertiesForKeys: resourceKeys,
                options: options
            )
        else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            do {
                let values = try fileURL.resourceValues(forKeys: Set(resourceKeys))
                if values.isSymbolicLink == true { continue }
                if values.isRegularFile != true { continue }
                if let alloc = values.totalFileAllocatedSize ?? values.fileAllocatedSize {
                    total &+= Int64(alloc)
                } else if let size = values.fileSize {
                    total &+= Int64(size)
                } else {
                    let attrs = try fm.attributesOfItem(atPath: fileURL.path)
                    if let n = (attrs[.size] as? NSNumber)?.int64Value { total &+= n }
                }
            } catch {
                // Ignore individual item errors and continue
                continue
            }
        }
        return total

    }
}

//
//  ExecutableProvenance.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Darwin
import Foundation
import MachO

/// dyld's launch path can now name a replacement app. Query the mapped vnode before hashing.
enum ExecutableProvenance {
    static var mappedURL: URL? {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let count = proc_regionfilename(getpid(), UInt64(UInt(bitPattern: header)), &buffer, UInt32(buffer.count))
        guard count > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil
    }
    static func digest(_ url: URL?) -> String? {
        guard let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size < 128 * 1024 * 1024, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SourceRevisionReader.hash(data)
    }
}

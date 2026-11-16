//
//  NativeRetroFontTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 29.10.2026.
import AppKit
import CoreText
import Testing
import MimicCore
@testable import Mimic

/// Resolve actual bundled faces and glyphs; a system fallback must not pass.
@MainActor struct NativeRetroFontTests {
    @Test(arguments: [false, true])
    func bundledFacesCoverRussianAndLatin(bold: Bool) throws {
        #expect(NativeRetro.missingFonts(.windows95).isEmpty)
        let font = NativeRetro.font(.windows95, bold: bold)
        #expect(font.fontName == (bold ? "MimicWin95-Bold" : "MimicWin95-Regular"))
        let url = try #require(CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL)
        #expect(url.deletingLastPathComponent().standardizedFileURL == MimicResources.bundle.bundleURL.standardizedFileURL)
        let sample = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯабвгдеёжзийклмнопрстуфхцчшщъыьэюя".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: sample.count)
        #expect(CTFontGetGlyphsForCharacters(font as CTFont, sample, &glyphs, sample.count))
        #expect(glyphs.allSatisfy { $0 != 0 })
        #expect(CTFontGetSymbolicTraits(font as CTFont).contains(.traitBold) == bold)
        #expect(font.pointSize == 11)
        #expect(font.ascender - font.descender <= 14)
    }

    @Test func headingAndLargeTextRetainPixelFamily() {
        for scale in [CGFloat(1), 1.25] {
            let heading = NativeRetro.font(.windows95, role: .heading, scale: scale)
            #expect(heading.fontName == "MimicWin95-Bold")
            #expect(heading.pointSize == 11 * scale)
            #expect(NativeRetro.font(.windows95, scale: scale).fontName == "MimicWin95-Regular")
        }
        #expect(NativeRetro.missingFonts(.tileGrid).isEmpty)
        #expect(NativeRetro.missingFonts(.tileGrid).isEmpty)
    }
}

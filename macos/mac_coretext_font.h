#pragma once

#ifdef __APPLE__

#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <cmath>
#include <cstdint>
#include <memory>
#include <unordered_map>
#include <vector>

struct MacGlyphEntry {
    r_tex_c* tex = nullptr;
    int width = 0;
    int height = 0;
    int advance = 0;
};

class MacCoreTextGlyphCache {
public:
    static MacCoreTextGlyphCache& Instance() {
        static MacCoreTextGlyphCache inst;
        return inst;
    }

    const MacGlyphEntry* GetGlyph(r_renderer_c* renderer, int height, char32_t cp) {
        if (!renderer || !renderer->texMan || height <= 0) {
            return nullptr;
        }
        if (texMan_ != renderer->texMan) {
            Clear();
            texMan_ = renderer->texMan;
        }

        uint64_t key = (uint64_t(uint32_t(height)) << 32) | uint64_t(uint32_t(cp));
        auto it = cache_.find(key);
        if (it != cache_.end()) {
            return it->second.tex ? &it->second : nullptr;
        }

        auto [inserted, _] = cache_.emplace(key, RasterizeGlyph(renderer, height, cp));
        return inserted->second.tex ? &inserted->second : nullptr;
    }

    void Clear() {
        for (auto& kv : cache_) {
            delete kv.second.tex;
        }
        cache_.clear();
        texMan_ = nullptr;
    }

private:
    MacCoreTextGlyphCache() : colorSpace_(CGColorSpaceCreateDeviceRGB()) {}
    ~MacCoreTextGlyphCache() {
        Clear();
        for (auto& kv : baseFonts_) {
            if (kv.second) CFRelease(kv.second);
        }
        if (colorSpace_) CGColorSpaceRelease(colorSpace_);
    }

    CTFontRef GetBaseFont(int fontSizePx) {
        auto it = baseFonts_.find(fontSizePx);
        if (it != baseFonts_.end()) return it->second;

        CGFloat sz = CGFloat(fontSizePx);
        CTFontRef f = CTFontCreateWithName(CFSTR("PingFangSC-Regular"), sz, nullptr);
        if (!f) f = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, sz, nullptr);
        baseFonts_[fontSizePx] = f;
        return f;
    }

    MacGlyphEntry RasterizeGlyph(r_renderer_c* renderer, int height, char32_t cp) {
        MacGlyphEntry out{};
        if (!colorSpace_) return out;

        UniChar utf16[2];
        CFIndex utf16Len = 0;
        if (cp <= 0xFFFF) {
            utf16[0] = UniChar(cp);
            utf16Len = 1;
        } else if (cp <= 0x10FFFF) {
            char32_t v = cp - 0x10000;
            utf16[0] = UniChar(0xD800 + (v >> 10));
            utf16[1] = UniChar(0xDC00 + (v & 0x3FF));
            utf16Len = 2;
        } else {
            return out;
        }

        int fontSizePx = std::max(8, int(std::lround(height * 0.86)));
        CTFontRef baseFont = GetBaseFont(fontSizePx);
        if (!baseFont) return out;

        CFStringRef strRef = CFStringCreateWithCharactersNoCopy(
            kCFAllocatorDefault, utf16, utf16Len, kCFAllocatorNull);
        if (!strRef) return out;

        CTFontRef font = CTFontCreateForString(baseFont, strRef, CFRangeMake(0, utf16Len));
        CFRelease(strRef);
        if (!font) {
            font = CTFontRef(CFRetain(baseFont));
        }

        CGGlyph glyphs[2] = {0, 0};
        if (!CTFontGetGlyphsForCharacters(font, utf16, glyphs, utf16Len)) {
            CFRelease(font);
            return out;
        }

        CGSize advances[2] = {};
        double adv = CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, glyphs, advances, 1);
        int advancePx = std::max(1, int(std::ceil(adv)));
        int texW = advancePx + 2;
        int texH = height;

        size_t byteCount = size_t(texW) * size_t(texH) * 4;
        scratchRgba_.assign(byteCount, 0);

        CGContextRef ctx = CGBitmapContextCreate(
            scratchRgba_.data(), size_t(texW), size_t(texH), 8, size_t(texW) * 4,
            colorSpace_, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        if (!ctx) {
            CFRelease(font);
            return out;
        }

        CGFloat descent = CTFontGetDescent(font);
        CGFloat ascent = CTFontGetAscent(font);
        CGFloat baselineY = std::max(descent, descent + (CGFloat(texH) - (ascent + descent)) * 0.5);

        CGContextSetShouldAntialias(ctx, true);
        CGContextSetAllowsAntialiasing(ctx, true);
        CGContextSetShouldSmoothFonts(ctx, true);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);

        CGPoint pos = CGPointMake(1.0, baselineY);
        CTFontDrawGlyphs(font, glyphs, &pos, 1, ctx);
        CGContextRelease(ctx);
        CFRelease(font);

        for (size_t i = 0; i < byteCount; i += 4) {
            if (scratchRgba_[i + 3] > 0) {
                scratchRgba_[i + 0] = 255;
                scratchRgba_[i + 1] = 255;
                scratchRgba_[i + 2] = 255;
            }
        }

        auto img = std::make_unique<image_c>(renderer->sys ? renderer->sys->con : nullptr);
        if (!img->CopyRaw(IMGTYPE_RGBA, dword(texW), dword(texH), scratchRgba_.data())) {
            return out;
        }

        r_tex_c* tex = new r_tex_c(renderer->texMan, std::move(img), TF_NOMIPMAP | TF_CLAMP);
        if (!tex || tex->status != r_tex_c::DONE) {
            delete tex;
            return out;
        }

        out = { tex, texW, texH, advancePx };
        return out;
    }

    r_ITexManager* texMan_ = nullptr;
    CGColorSpaceRef colorSpace_ = nullptr;
    std::unordered_map<int, CTFontRef> baseFonts_;
    std::unordered_map<uint64_t, MacGlyphEntry> cache_;
    std::vector<uint8_t> scratchRgba_;
};

#endif // __APPLE__

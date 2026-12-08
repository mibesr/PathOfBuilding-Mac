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
        uint64_t key = (static_cast<uint64_t>(static_cast<uint32_t>(height)) << 32) |
                       static_cast<uint64_t>(static_cast<uint32_t>(cp));
        auto it = cache_.find(key);
        if (it != cache_.end()) {
            return it->second.tex ? &it->second : nullptr;
        }

        MacGlyphEntry entry = RasterizeGlyph(renderer, height, cp);
        auto [inserted, _] = cache_.emplace(key, entry);
        return inserted->second.tex ? &inserted->second : nullptr;
    }

    void Clear() {
        for (auto& kv : cache_) {
            delete kv.second.tex;
        }
        cache_.clear();
    }

private:
    MacCoreTextGlyphCache() = default;
    ~MacCoreTextGlyphCache() { Clear(); }

    MacGlyphEntry RasterizeGlyph(r_renderer_c* renderer, int height, char32_t cp) {
        MacGlyphEntry out{};

        UniChar utf16[2];
        CFIndex utf16Len = 0;
        if (cp <= 0xFFFF) {
            utf16[0] = static_cast<UniChar>(cp);
            utf16Len = 1;
        } else if (cp <= 0x10FFFF) {
            char32_t v = cp - 0x10000;
            utf16[0] = static_cast<UniChar>(0xD800 + (v >> 10));
            utf16[1] = static_cast<UniChar>(0xDC00 + (v & 0x3FF));
            utf16Len = 2;
        } else {
            return out;
        }

        CGFloat fontSize = static_cast<CGFloat>(height) * 0.86;
        if (fontSize < 8.0) fontSize = 8.0;

        CTFontRef baseFont = CTFontCreateWithName(CFSTR("PingFangSC-Regular"), fontSize, nullptr);
        if (!baseFont) {
            baseFont = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, fontSize, nullptr);
        }
        if (!baseFont) {
            return out;
        }

        CFStringRef strRef = CFStringCreateWithCharacters(kCFAllocatorDefault, utf16, utf16Len);
        if (!strRef) {
            CFRelease(baseFont);
            return out;
        }

        CTFontRef font = CTFontCreateForString(baseFont, strRef, CFRangeMake(0, utf16Len));
        CFRelease(strRef);
        if (!font) {
            font = baseFont;
        } else {
            CFRelease(baseFont);
        }

        CGGlyph glyphs[2] = {0, 0};
        if (!CTFontGetGlyphsForCharacters(font, utf16, glyphs, utf16Len)) {
            CFRelease(font);
            return out;
        }

        CGSize advances[2] = {};
        double adv = CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, glyphs, advances, 1);
        int advancePx = static_cast<int>(std::ceil(adv));
        if (advancePx < 1) advancePx = height;

        int texW = advancePx + 2;
        int texH = height;

        std::vector<uint8_t> rgba(static_cast<size_t>(texW) * static_cast<size_t>(texH) * 4, 0);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(
            rgba.data(),
            static_cast<size_t>(texW),
            static_cast<size_t>(texH),
            8,
            static_cast<size_t>(texW) * 4,
            cs,
            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
        );
        CGColorSpaceRelease(cs);

        if (!ctx) {
            CFRelease(font);
            return out;
        }

        CGFloat descent = CTFontGetDescent(font);
        CGFloat ascent = CTFontGetAscent(font);
        CGFloat totalH = ascent + descent;
        CGFloat baselineY = descent + (static_cast<CGFloat>(texH) - totalH) * 0.5;
        if (baselineY < descent) baselineY = descent;

        CGContextSetShouldAntialias(ctx, true);
        CGContextSetAllowsAntialiasing(ctx, true);
        CGContextSetShouldSmoothFonts(ctx, true);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);

        CGPoint pos = CGPointMake(1.0, baselineY);
        CTFontDrawGlyphs(font, glyphs, &pos, 1, ctx);

        CGContextRelease(ctx);
        CFRelease(font);

        for (size_t i = 0; i < rgba.size(); i += 4) {
            uint8_t a = rgba[i + 3];
            if (a > 0) {
                rgba[i + 0] = 255;
                rgba[i + 1] = 255;
                rgba[i + 2] = 255;
            }
        }

        auto img = std::make_unique<image_c>(renderer->sys ? renderer->sys->con : nullptr);
        if (!img->CopyRaw(IMGTYPE_RGBA, static_cast<dword>(texW), static_cast<dword>(texH), rgba.data())) {
            return out;
        }

        r_tex_c* tex = new r_tex_c(renderer->texMan, std::move(img), TF_NOMIPMAP | TF_CLAMP);
        if (!tex || tex->status != r_tex_c::DONE) {
            delete tex;
            return out;
        }

        out.tex = tex;
        out.width = texW;
        out.height = texH;
        out.advance = advancePx;
        return out;
    }

    std::unordered_map<uint64_t, MacGlyphEntry> cache_;
};

#endif // __APPLE__

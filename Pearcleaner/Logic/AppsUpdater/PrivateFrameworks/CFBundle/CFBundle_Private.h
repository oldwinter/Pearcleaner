// Modified by oldwinter. Only the system declaration is needed here.
// Previous header in Latest — Copyright © 2022 Max Langer. All rights reserved.
// https://github.com/apple-oss-distributions/CF/blob/dc54c6bb1c1e5e0b9486c1d26dd5bef110b20bf3/CFBundlePriv.h#L242-L243
#import <CoreFoundation/CoreFoundation.h>

CF_EXPORT void _CFBundleFlushBundleCaches(CFBundleRef) __attribute__((weak_import));

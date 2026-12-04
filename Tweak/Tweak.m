// DouyinInsChat probe v0.0.1
// Read-only structure probe for Douyin's IM/chat pages (target app 41.2.0).
// Goal: learn the real class names & view hierarchy of the chat page so a
// later build can restyle it Instagram-like (own purple gradient bubbles,
// peer gray bubbles, white background, pill input bar). This build changes
// NO UI behaviour:
//   - the only passive hook is UIViewController -viewDidAppear: (records,
//     then calls the original implementation);
//   - the only other hook is AWESettingsViewModel -sectionDataArray, used
//     solely to add one settings row "Ins 探针：导出日志" that shares the
//     probe log via UIActivityViewController.
// Both hooks are plain ObjC runtime swizzles (method_setImplementation),
// no Substrate dependency, so the dylib also works when LCSign injects it
// straight into the IPA.
//
// Log: sandbox Documents/DouyinInsChat.log (append, synchronously flushed).
// When a view controller whose class name contains IM / Chat / Message
// appears (once per class per launch), the log gains:
//   1. the VC's class name + superclass chain;
//   2. a recursive dump of its view hierarchy (class + frame, depth <= 12,
//      <= 60 children per level, ~200KB cap, truncation noted);
//   3. the distinct UITableViewCell / UICollectionViewCell subclass names
//      found inside that hierarchy (message-bubble cell candidates);
//   4. (first dump only) the full ObjC class list filtered by
//      *IM* / *AWEIM* / *Bubble* / *MessageCell* / *Chat*, sorted, deduped,
//      with the total count noted.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

static NSString * const kICLogFileName = @"DouyinInsChat.log";
static NSString * const kICSettingsIdentifier = @"DouyinInsChat.Settings";
static NSString * const kICEntryTitle = @"Ins 探针：导出日志";

#pragma mark - log plumbing

static dispatch_queue_t gICLogQueue;
static NSFileHandle *gICLogHandle;

static NSString *ICLogPath(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return docs ? [docs stringByAppendingPathComponent:kICLogFileName] : nil;
}

static void ICAppendText(NSString *text) {
    if (!text.length) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gICLogQueue = dispatch_queue_create("com.sahil.douyininschat.log", DISPATCH_QUEUE_SERIAL);
        NSString *path = ICLogPath();
        if (path) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
                [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
            }
            gICLogHandle = [NSFileHandle fileHandleForWritingAtPath:path];
            [gICLogHandle seekToEndOfFile];
        }
    });
    if (!gICLogQueue) return;
    dispatch_sync(gICLogQueue, ^{
        @try {
            NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
            if (data && gICLogHandle) {
                [gICLogHandle writeData:data];
                [gICLogHandle synchronizeFile];
            }
        } @catch (id e) {}
    });
}

static void ICLogLine(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
    });
    ICAppendText([NSString stringWithFormat:@"[%@] %@\n", [fmt stringFromDate:[NSDate date]], msg]);
}

static NSString *ICTimestampNow(void) {
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    });
    return [fmt stringFromDate:[NSDate date]];
}

#pragma mark - runtime helpers (property-safe KVC, same approach as DLEntry)

static BOOL ICClassHasProperty(Class cls, NSString *name) {
    if (!cls || !name.length) return NO;
    const char *cname = name.UTF8String;
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        if (class_getProperty(c, cname)) return YES;
    }
    return NO;
}

static BOOL ICObjectHasProperty(id obj, NSString *name) {
    return obj && ICClassHasProperty([obj class], name);
}

static id ICSafeGet(id obj, NSString *key) {
    if (!obj || !ICObjectHasProperty(obj, key)) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (NSException *e) {
        return nil;
    }
}

static BOOL ICSafeSet(id obj, NSString *key, id value) {
    if (!obj || !ICObjectHasProperty(obj, key)) return NO;
    @try {
        [obj setValue:value forKey:key];
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

static BOOL ICPropertyIsReadOnly(Class cls, NSString *name) {
    const char *cname = name.UTF8String;
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        objc_property_t p = class_getProperty(c, cname);
        if (p) {
            const char *attrs = property_getAttributes(p);
            return attrs && strstr(attrs, ",R") != NULL;
        }
    }
    return YES;
}

static NSArray<NSString *> *ICAllPropertyNames(Class cls) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (Class c = cls; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        objc_property_t *props = class_copyPropertyList(c, &count);
        for (unsigned int i = 0; i < count; i++) {
            NSString *name = @(property_getName(props[i]));
            if (![seen containsObject:name]) {
                [seen addObject:name];
                [names addObject:name];
            }
        }
        free(props);
    }
    return names;
}

static UIWindow *ICKeyWindow(void) {
    UIWindow *key = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { key = w; break; }
        }
        if (!key && ((UIWindowScene *)scene).windows.count > 0) {
            key = ((UIWindowScene *)scene).windows.firstObject;
        }
        if (key) break;
    }
    if (!key) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        key = [UIApplication sharedApplication].keyWindow;
#pragma clang diagnostic pop
    }
    return key;
}

static UIViewController *ICTopViewController(UIViewController *vc) {
    if (!vc) return nil;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        return ICTopViewController([(UINavigationController *)vc visibleViewController]);
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        return ICTopViewController([(UITabBarController *)vc selectedViewController]);
    }
    return vc;
}

#pragma mark - class list (item 4)

static NSString *ICClassListText(void) {
    @try {
        NSArray<NSString *> *patterns = @[@"IM", @"AWEIM", @"Bubble", @"MessageCell", @"Chat"];
        int total = objc_getClassList(NULL, 0);
        if (total <= 0) return @"== ObjC class list ==\n(no classes enumerated)\n";
        int capacity = total + 512;
        Class *classes = (Class *)malloc(sizeof(Class) * (size_t)capacity);
        if (!classes) return @"== ObjC class list ==\n(alloc failed)\n";
        int count = objc_getClassList(classes, capacity);
        NSMutableSet<NSString *> *matched = [NSMutableSet set];
        for (int i = 0; i < count; i++) {
            const char *name = class_getName(classes[i]);
            if (!name) continue;
            NSString *clsName = @(name);
            for (NSString *pat in patterns) {
                if ([clsName containsString:pat]) {
                    [matched addObject:clsName];
                    break;
                }
            }
        }
        free(classes);
        NSArray<NSString *> *sorted = [matched.allObjects sortedArrayUsingSelector:@selector(compare:)];
        NSMutableString *s = [NSMutableString stringWithFormat:
            @"== ObjC class list: %lu matched (patterns *IM* *AWEIM* *Bubble* *MessageCell* *Chat*), %d classes total ==\n",
            (unsigned long)sorted.count, count];
        NSUInteger cap = 4000;
        NSUInteger n = MIN(sorted.count, cap);
        for (NSUInteger i = 0; i < n; i++) {
            [s appendFormat:@"%@\n", sorted[i]];
        }
        if (sorted.count > cap) {
            [s appendFormat:@"... (class list truncated: %lu more not written)\n",
             (unsigned long)(sorted.count - cap)];
        }
        return s;
    } @catch (NSException *e) {
        return [NSString stringWithFormat:@"== ObjC class list ==\n(exception: %@)\n", e];
    }
}

#pragma mark - hierarchy dump (items 1-3)

static NSString *ICSuperclassChain(Class cls) {
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        [chain addObject:NSStringFromClass(c)];
        if (c == [NSObject class]) break;
    }
    return [chain componentsJoinedByString:@" < "];
}

typedef struct {
    NSMutableString *out;
    NSUInteger budget;          // chars
    BOOL stopped;
    NSMutableSet<NSString *> *cellClasses;
} ICDumpContext;

static void ICDumpView(UIView *view, NSInteger depth, ICDumpContext *ctx) {
    if (!view || ctx->stopped) return;
    @try {
        NSMutableString *line = [NSMutableString string];
        for (NSInteger i = 0; i < depth; i++) [line appendString:@"  "];
        [line appendFormat:@"%@ frame=%@%@\n",
         NSStringFromClass([view class]),
         NSStringFromCGRect(view.frame),
         view.hidden ? @" hidden" : @""];
        [ctx->out appendString:line];
        if (ctx->out.length > ctx->budget) {
            [ctx->out appendString:@"... (dump truncated at ~200KB budget)\n"];
            ctx->stopped = YES;
            return;
        }
        if ([view isKindOfClass:[UITableViewCell class]] ||
            [view isKindOfClass:[UICollectionViewCell class]]) {
            [ctx->cellClasses addObject:NSStringFromClass([view class])];
        }
        NSArray<UIView *> *subs = view.subviews;
        if (depth >= 12) {
            if (subs.count > 0) {
                NSMutableString *note = [NSMutableString string];
                for (NSInteger i = 0; i < depth + 1; i++) [note appendString:@"  "];
                [note appendFormat:@"... (depth cap 12: %lu subviews not expanded)\n",
                 (unsigned long)subs.count];
                [ctx->out appendString:note];
            }
            return;
        }
        NSUInteger limit = MIN(subs.count, (NSUInteger)60);
        for (NSUInteger i = 0; i < limit; i++) {
            ICDumpView(subs[i], depth + 1, ctx);
            if (ctx->stopped) return;
        }
        if (subs.count > 60) {
            NSMutableString *note = [NSMutableString string];
            for (NSInteger i = 0; i < depth + 1; i++) [note appendString:@"  "];
            [note appendFormat:@"... (%lu more subviews truncated at 60/level)\n",
             (unsigned long)(subs.count - 60)];
            [ctx->out appendString:note];
        }
    } @catch (NSException *e) {
        [ctx->out appendFormat:@"(dump exception at depth %ld: %@)\n", (long)depth, e];
    }
}

static NSMutableSet<NSString *> *gICRecordedClasses;
static BOOL gICClassListDumped = NO;

static void ICDumpViewController(UIViewController *vc) {
    // Runs async on the main queue (spec: dump off the viewDidAppear call
    // path, but view reads stay on the main thread).
    @try {
        NSMutableString *s = [NSMutableString string];
        [s appendFormat:@"\n==== VC %@ ====\n", ICTimestampNow()];
        [s appendFormat:@"class: %@\n", NSStringFromClass([vc class])];
        [s appendFormat:@"super: %@\n", ICSuperclassChain([vc class])];
        if (vc.title.length) [s appendFormat:@"title: %@\n", vc.title];
        [s appendFormat:@"view class: %@\n", NSStringFromClass([vc.view class])];

        ICDumpContext ctx;
        ctx.out = [NSMutableString string];
        ctx.budget = 200 * 1024;
        ctx.stopped = NO;
        ctx.cellClasses = [NSMutableSet set];
        [s appendString:@"-- view hierarchy (class + frame) --\n"];
        ICDumpView(vc.view, 0, &ctx);
        [s appendString:ctx.out];

        NSArray<NSString *> *cells = [ctx.cellClasses.allObjects sortedArrayUsingSelector:@selector(compare:)];
        [s appendFormat:@"-- cell subclasses in hierarchy (%lu) --\n", (unsigned long)cells.count];
        for (NSString *name in cells) [s appendFormat:@"%@\n", name];

        if (!gICClassListDumped) {
            gICClassListDumped = YES;
            [s appendString:ICClassListText()];
        }
        [s appendString:@"==== end VC ====\n"];
        ICAppendText(s);
    } @catch (NSException *e) {
        ICLogLine(@"[probe] dump exception: %@", e);
    }
}

#pragma mark - log export

static void ICExportLog(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            UIViewController *top = ICTopViewController(ICKeyWindow().rootViewController);
            if (!top) {
                ICLogLine(@"[export] no top view controller");
                return;
            }
            NSString *path = ICLogPath();
            NSArray *items = nil;
            if (path && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
                items = @[[NSURL fileURLWithPath:path]];
            } else {
                // No log yet: share an instantly generated class-list text.
                items = @[ICClassListText()];
            }
            UIActivityViewController *avc =
                [[UIActivityViewController alloc] initWithActivityItems:items
                                                   applicationActivities:nil];
            avc.popoverPresentationController.sourceView = top.view;
            avc.popoverPresentationController.sourceRect =
                CGRectMake(top.view.bounds.size.width / 2.0, top.view.bounds.size.height / 2.0, 1, 1);
            [top presentViewController:avc animated:YES completion:nil];
            ICLogLine(@"[export] share sheet presented (%@)", items.firstObject ? @"log file" : @"?");
        } @catch (NSException *e) {
            ICLogLine(@"[export] exception: %@", e);
        }
    });
}

#pragma mark - settings entry (AWESettingsViewModel.sectionDataArray injection)

static char kICNativeItemTagKey;
static BOOL gICSettingsHookInstalled = NO;
static NSArray *(*gICOrigSectionDataArray)(id, SEL) = NULL;

static BOOL ICItemIsOurs(id item) {
    if (!item) return NO;
    if (objc_getAssociatedObject(item, &kICNativeItemTagKey)) return YES;
    for (NSString *key in @[@"identifier", @"itemIdentifier", @"uniqueIdentifier",
                            @"itemID", @"itemId", @"key"]) {
        id v = ICSafeGet(item, key);
        if ([v isKindOfClass:[NSString class]] && [v isEqualToString:kICSettingsIdentifier]) return YES;
    }
    for (NSString *key in @[@"title", @"itemTitle", @"name"]) {
        id v = ICSafeGet(item, key);
        if ([v isKindOfClass:[NSString class]] && [v isEqualToString:kICEntryTitle]) return YES;
    }
    return NO;
}

static id ICFirstItemInSections(NSArray *sections) {
    for (id section in sections) {
        id items = ICSafeGet(section, @"itemArray");
        if ([items isKindOfClass:[NSArray class]] && [(NSArray *)items count]) {
            return [(NSArray *)items firstObject];
        }
    }
    return nil;
}

static BOOL ICPropertySafeToClone(NSString *name) {
    static NSSet<NSString *> *exactSkip;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exactSkip = [NSSet setWithObjects:
            @"hash", @"superclass", @"description", @"debugDescription",
            @"indexPath", @"sectionIndex", @"delegate", @"cell", @"tableView",
            @"cellTappedBlock", nil];
    });
    if ([exactSkip containsObject:name]) return NO;
    if ([name hasSuffix:@"Block"]) return NO;
    if ([name hasSuffix:@"Delegate"]) return NO;
    return YES;
}

static void ICCloneSafeProperties(id tpl, id target) {
    if (!tpl || !target) return;
    for (NSString *name in ICAllPropertyNames([tpl class])) {
        if (!ICPropertySafeToClone(name)) continue;
        if (ICPropertyIsReadOnly([tpl class], name)) continue;
        if (!ICObjectHasProperty(target, name)) continue;
        id value = ICSafeGet(tpl, name);
        if (value) ICSafeSet(target, name, value);
    }
}

static id ICBuildOurItem(id tpl) {
    id item = nil;
    if (tpl) {
        @try { item = [tpl copy]; } @catch (NSException *e) { item = nil; }
        if (item && [item class] != [tpl class]) item = nil;
    }
    if (!item && tpl) {
        @try { item = [[[tpl class] alloc] init]; } @catch (NSException *e) { item = nil; }
        if (item) ICCloneSafeProperties(tpl, item);
    }
    if (!item) {
        Class itemClass = NSClassFromString(@"AWESettingItemModel");
        if (itemClass) {
            @try { item = [[itemClass alloc] init]; } @catch (NSException *e) { item = nil; }
        }
    }
    if (!item) return nil;

    for (NSString *key in @[@"title", @"itemTitle", @"name"]) {
        if (ICObjectHasProperty(item, key)) {
            ICSafeSet(item, key, kICEntryTitle);
            break;
        }
    }
    for (NSString *key in @[@"identifier", @"itemIdentifier", @"uniqueIdentifier",
                            @"itemID", @"itemId", @"key"]) {
        if (ICObjectHasProperty(item, key)) {
            ICSafeSet(item, key, kICSettingsIdentifier);
            break;
        }
    }
    ICSafeSet(item, @"isEnable", @YES);
    if (ICObjectHasProperty(item, @"cellTappedBlock")) {
        void (^tapBlock)(void) = ^{
            ICExportLog();
        };
        ICSafeSet(item, @"cellTappedBlock", [tapBlock copy]);
    }
    objc_setAssociatedObject(item, &kICNativeItemTagKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return item;
}

static id ICBuildOurSection(NSArray *sections) {
    id item = ICBuildOurItem(ICFirstItemInSections(sections));
    if (!item) return nil;
    id section = nil;
    id templateSection = sections.firstObject;
    if (templateSection) {
        @try { section = [templateSection copy]; } @catch (NSException *e) { section = nil; }
        if (section && [section class] != [templateSection class]) section = nil;
        if (section && !ICSafeSet(section, @"itemArray", @[item])) section = nil;
        if (section && ICObjectHasProperty(section, @"sectionHeaderTitle") &&
            !ICPropertyIsReadOnly([section class], @"sectionHeaderTitle")) {
            @try { [section setValue:nil forKey:@"sectionHeaderTitle"]; }
            @catch (NSException *e) {}
        }
    }
    if (!section) {
        Class sectionClass = NSClassFromString(@"AWESettingSectionModel");
        if (!sectionClass && templateSection) sectionClass = [templateSection class];
        if (sectionClass) {
            @try { section = [[sectionClass alloc] init]; } @catch (NSException *e) { section = nil; }
            if (section && !ICSafeSet(section, @"itemArray", @[item])) section = nil;
        }
    }
    return section;
}

static NSArray *ICInjectIntoSections(NSArray *sections) {
    if (!sections) return sections;
    @try {
        for (id section in sections) {
            id items = ICSafeGet(section, @"itemArray");
            if (![items isKindOfClass:[NSArray class]]) continue;
            for (id item in (NSArray *)items) {
                if (ICItemIsOurs(item)) return sections;   // already injected
            }
        }
        id ourSection = ICBuildOurSection(sections);
        if (!ourSection) {
            ICLogLine(@"[settings] build section failed, no injection this time");
            return sections;
        }
        NSMutableArray *copy = [sections mutableCopy];
        NSUInteger insertIndex = MIN((NSUInteger)1, copy.count);
        [copy insertObject:ourSection atIndex:insertIndex];
        static BOOL loggedOnce = NO;
        if (!loggedOnce) {
            loggedOnce = YES;
            ICLogLine(@"[settings] entry injected at index %lu", (unsigned long)insertIndex);
        }
        return copy;
    } @catch (NSException *e) {
        ICLogLine(@"[settings] inject exception: %@", e);
        return sections;
    }
}

static NSArray *ICSectionDataArrayHook(id self, SEL _cmd) {
    NSArray *orig = gICOrigSectionDataArray ? gICOrigSectionDataArray(self, _cmd) : nil;
    return ICInjectIntoSections(orig);
}

static void ICInstallSettingsHook(void) {
    if (gICSettingsHookInstalled) return;
    Class vmClass = NSClassFromString(@"AWESettingsViewModel");
    if (!vmClass) return;
    Method m = class_getInstanceMethod(vmClass, @selector(sectionDataArray));
    if (!m) return;
    gICOrigSectionDataArray = (NSArray *(*)(id, SEL))method_getImplementation(m);
    method_setImplementation(m, (IMP)ICSectionDataArrayHook);
    gICSettingsHookInstalled = YES;
    ICLogLine(@"[settings] AWESettingsViewModel.sectionDataArray swizzled");
}

#pragma mark - viewDidAppear passive probe hook

static void (*gICOrigViewDidAppear)(id, SEL, BOOL) = NULL;

static void ICViewDidAppearHook(id self, SEL _cmd, BOOL animated) {
    if (gICOrigViewDidAppear) gICOrigViewDidAppear(self, _cmd, animated);
    @try {
        if (![self isKindOfClass:[UIViewController class]]) return;
        NSString *clsName = NSStringFromClass([self class]);
        if ([clsName containsString:@"Setting"]) {
            ICInstallSettingsHook();
        }
        if (!([clsName containsString:@"IM"] ||
              [clsName containsString:@"Chat"] ||
              [clsName containsString:@"Message"])) {
            return;
        }
        BOOL shouldDump = NO;
        @synchronized (gICRecordedClasses) {
            if (![gICRecordedClasses containsObject:clsName]) {
                [gICRecordedClasses addObject:clsName];
                shouldDump = YES;
            }
        }
        if (shouldDump) {
            UIViewController *vc = (UIViewController *)self;
            dispatch_async(dispatch_get_main_queue(), ^{
                ICDumpViewController(vc);
            });
        }
    } @catch (id e) {}
}

static void ICInstallViewDidAppearHook(void) {
    Method m = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
    if (!m) return;
    gICOrigViewDidAppear = (void (*)(id, SEL, BOOL))method_getImplementation(m);
    method_setImplementation(m, (IMP)ICViewDidAppearHook);
}

#pragma mark - install

__attribute__((constructor)) static void ICInit(void) {
    @autoreleasepool {
        gICRecordedClasses = [NSMutableSet set];
        ICInstallViewDidAppearHook();
        ICLogLine(@"[init] DouyinInsChat probe v0.0.1 loaded, app=%@ ios=%@",
                  [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
                  [[UIDevice currentDevice] systemVersion]);
        // The settings view model class may not be registered yet at load
        // time; retry the settings hook install for a while.
        for (NSInteger t = 2; t <= 120; t += 8) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                ICInstallSettingsHook();
            });
        }
    }
}

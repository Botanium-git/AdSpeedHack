#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <WebKit/WebKit.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <math.h>

static NSString * const kAddSpeedHackVersion = @"1.14.0";
static NSString * const kAddSpeedHackLogDirectory = @"AdSpeedHackLogs";
static NSString * const kAddSpeedHackVersionDirectory = @"ver.1.14.0";
static NSString * const kAddSpeedHackLogStem = @"ASH_ver.1.14.0_log";
static NSString * const kAddSpeedHackBatchStem = @"ASH_ver.1.14.0_batch";

static dispatch_queue_t AddSpeedHackLogQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.adspeedhack.log", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString *AddSpeedHackRootLogDirectoryPath(void)
{
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = paths.firstObject;
    if (documents.length == 0) return nil;
    return [documents stringByAppendingPathComponent:kAddSpeedHackLogDirectory];
}

static NSString *AddSpeedHackLogDirectoryPath(void)
{
    NSString *root = AddSpeedHackRootLogDirectoryPath();
    return root.length ? [root stringByAppendingPathComponent:kAddSpeedHackVersionDirectory] : nil;
}

static NSString *AddSpeedHackArchiveDirectoryPath(void)
{
    NSString *directory = AddSpeedHackLogDirectoryPath();
    return directory.length ? [directory stringByAppendingPathComponent:@"Archive"] : nil;
}

static NSString *AddSpeedHackCounterPath(void)
{
    NSString *directory = AddSpeedHackLogDirectoryPath();
    return directory.length ? [directory stringByAppendingPathComponent:@".last_log_number"] : nil;
}

static NSString *AddSpeedHackBatchCounterPath(void)
{
    NSString *directory = AddSpeedHackArchiveDirectoryPath();
    return directory.length ? [directory stringByAppendingPathComponent:@".last_batch_number"] : nil;
}

static NSString *AddSpeedHackNumberedLogName(NSUInteger number)
{
    return [NSString stringWithFormat:@"%@_%02lu.jsonl", kAddSpeedHackLogStem, (unsigned long)number];
}

static NSString *AddSpeedHackNumberedLogPath(NSUInteger number)
{
    NSString *directory = AddSpeedHackLogDirectoryPath();
    return directory.length ? [directory stringByAppendingPathComponent:AddSpeedHackNumberedLogName(number)] : nil;
}

static NSUInteger AddSpeedHackReadUnsignedCounter(NSString *path)
{
    if (path.length == 0) return 0;
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSInteger value = s.integerValue;
    return value > 0 ? (NSUInteger)value : 0;
}

static void AddSpeedHackWriteUnsignedCounter(NSString *path, NSUInteger value)
{
    if (path.length == 0) return;
    [[NSString stringWithFormat:@"%lu", (unsigned long)value]
        writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void AddSpeedHackEnsureLogDirectories(void)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *directory = AddSpeedHackLogDirectoryPath();
    NSString *archive = AddSpeedHackArchiveDirectoryPath();
    if (directory.length) [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    if (archive.length) [fm createDirectoryAtPath:archive withIntermediateDirectories:YES attributes:nil error:nil];
}

static void AddSpeedHackPruneArchives(void)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *archive = AddSpeedHackArchiveDirectoryPath();
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:archive error:nil];
    if (!files) return;

    NSString *escaped = [NSRegularExpression escapedPatternForString:kAddSpeedHackBatchStem];
    NSString *pattern = [NSString stringWithFormat:@"^%@_(\\d+)\\.jsonl$", escaped];
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSMutableArray<NSDictionary *> *batches = [NSMutableArray array];

    for (NSString *name in files) {
        NSTextCheckingResult *m = [rx firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
        if (!m || m.numberOfRanges < 2) continue;
        NSString *n = [name substringWithRange:[m rangeAtIndex:1]];
        [batches addObject:@{@"name":name, @"number":@([n integerValue])}];
    }

    [batches sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"number"] compare:b[@"number"]];
    }];

    while (batches.count > 10) {
        NSString *name = batches.firstObject[@"name"];
        [fm removeItemAtPath:[archive stringByAppendingPathComponent:name] error:nil];
        [batches removeObjectAtIndex:0];
    }
}

static BOOL AddSpeedHackArchiveNumberedLogs(void)
{
    AddSpeedHackEnsureLogDirectories();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *archive = AddSpeedHackArchiveDirectoryPath();
    if (archive.length == 0) return NO;

    NSMutableArray<NSDictionary *> *sources = [NSMutableArray array];
    for (NSUInteger n = 1; n <= 99; n++) {
        NSString *path = AddSpeedHackNumberedLogPath(n);
        if ([fm fileExistsAtPath:path]) [sources addObject:@{@"number":@(n), @"path":path}];
    }
    if (sources.count == 0) return YES;

    NSUInteger batchNumber = AddSpeedHackReadUnsignedCounter(AddSpeedHackBatchCounterPath()) + 1;
    NSString *batchName = [NSString stringWithFormat:@"%@_%03lu.jsonl", kAddSpeedHackBatchStem, (unsigned long)batchNumber];
    NSString *batchPath = [archive stringByAppendingPathComponent:batchName];
    [fm createFileAtPath:batchPath contents:nil attributes:nil];
    NSFileHandle *out = [NSFileHandle fileHandleForWritingAtPath:batchPath];
    if (!out) return NO;

    BOOL ok = YES;
    @try {
        for (NSDictionary *source in sources) {
            NSUInteger number = [source[@"number"] unsignedIntegerValue];
            NSString *path = source[@"path"];
            NSDictionary *boundary = @{
                @"event": @"archived_ad_log_boundary",
                @"version": kAddSpeedHackVersion,
                @"source_log": AddSpeedHackNumberedLogName(number)
            };
            NSData *json = [NSJSONSerialization dataWithJSONObject:boundary options:0 error:nil];
            if (json) {
                [out writeData:json];
                const char nl = '\n';
                [out writeData:[NSData dataWithBytes:&nl length:1]];
            }
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data.length) {
                [out writeData:data];
                const unsigned char *bytes = data.bytes;
                if (bytes[data.length - 1] != '\n') {
                    const char nl = '\n';
                    [out writeData:[NSData dataWithBytes:&nl length:1]];
                }
            }
        }
        [out closeFile];
    } @catch (__unused NSException *exception) {
        ok = NO;
        @try { [out closeFile]; } @catch (__unused NSException *closeException) {}
    }
    if (!ok) return NO;

    for (NSDictionary *source in sources) [fm removeItemAtPath:source[@"path"] error:nil];
    AddSpeedHackWriteUnsignedCounter(AddSpeedHackBatchCounterPath(), batchNumber);
    AddSpeedHackWriteUnsignedCounter(AddSpeedHackCounterPath(), 0);
    AddSpeedHackPruneArchives();
    return YES;
}

static NSUInteger AddSpeedHackNextLogNumber(void)
{
    AddSpeedHackEnsureLogDirectories();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSUInteger last = AddSpeedHackReadUnsignedCounter(AddSpeedHackCounterPath());

    if (last >= 1 && last <= 99) {
        NSString *lastPath = AddSpeedHackNumberedLogPath(last);
        if (![fm fileExistsAtPath:lastPath]) {
            // Only the immediately previous number may be reused after the user renames it.
            return last;
        }
    }

    if (last >= 99) {
        if (!AddSpeedHackArchiveNumberedLogs()) return 0;
        last = 0;
    }

    NSUInteger next = last + 1;
    AddSpeedHackWriteUnsignedCounter(AddSpeedHackCounterPath(), next);
    return next;
}

static NSString *AddSpeedHackNewLogPath(void)
{
    NSUInteger number = AddSpeedHackNextLogNumber();
    if (number < 1 || number > 99) return nil;
    AddSpeedHackWriteUnsignedCounter(AddSpeedHackCounterPath(), number);
    return AddSpeedHackNumberedLogPath(number);
}

static NSString *gAddSpeedHackActiveLogPath = nil;


static NSString *AddSpeedHackTimestamp(void)
{
    static NSISO8601DateFormatter *formatter;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSISO8601DateFormatter alloc] init];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    return [formatter stringFromDate:[NSDate date]];
}


static NSString *AddSpeedHackNormalizedIdentityURL(NSString *value)
{
    if (value.length == 0) return @"";
    NSURLComponents *components = [NSURLComponents componentsWithString:value];
    if (!components) return value.length > 512 ? [value substringToIndex:512] : value;

    components.query = nil;
    components.fragment = nil;
    NSString *scheme = components.scheme.lowercaseString ?: @"";
    NSString *host = components.host.lowercaseString ?: @"";
    NSString *path = components.percentEncodedPath ?: @"";

    if ([scheme isEqualToString:@"file"]) {
        NSString *last = path.lastPathComponent ?: @"";
        return last.length ? [@"file://" stringByAppendingString:last] : @"file://";
    }
    if (host.length) {
        NSString *base = [NSString stringWithFormat:@"%@://%@%@", scheme.length ? scheme : @"https", host, path];
        return base.length > 512 ? [base substringToIndex:512] : base;
    }
    NSString *fallback = components.string ?: value;
    return fallback.length > 512 ? [fallback substringToIndex:512] : fallback;
}

static NSString *AddSpeedHackAdNetworkCandidate(NSArray<NSString *> *urls)
{
    NSString *joined = [[urls componentsJoinedByString:@" "] lowercaseString];
    if ([joined containsString:@"moloco"]) return @"moloco";
    if ([joined containsString:@"doubleclick"] || [joined containsString:@"googleads"] || [joined containsString:@"googlesyndication"] || [joined containsString:@"admob"]) return @"google";
    if ([joined containsString:@"applovin"]) return @"applovin";
    if ([joined containsString:@"unityads"] || [joined containsString:@"unity3d"]) return @"unity";
    if ([joined containsString:@"ironsource"] || [joined containsString:@"supersonicads"]) return @"ironsource";
    if ([joined containsString:@"mintegral"] || [joined containsString:@"mtgcdn"]) return @"mintegral";
    if ([joined containsString:@"vungle"] || [joined containsString:@"liftoff"]) return @"vungle_liftoff";
    if ([joined containsString:@"pangle"] || [joined containsString:@"pangleglobal"] || [joined containsString:@"bytedance"]) return @"pangle";
    if ([joined containsString:@"inmobi"]) return @"inmobi";
    if ([joined containsString:@"fyber"] || [joined containsString:@"inner-active"] || [joined containsString:@"digitalturbine"]) return @"fyber_digital_turbine";
    if ([joined containsString:@"chartboost"]) return @"chartboost";
    if ([joined containsString:@"facebook"] || [joined containsString:@"audiencenetwork"]) return @"meta_audience_network";
    return @"unknown";
}

static NSArray<NSString *> *AddSpeedHackCreativeIDCandidates(NSArray<NSString *> *urls)
{
    NSMutableOrderedSet<NSString *> *values = [NSMutableOrderedSet orderedSet];
    NSArray<NSString *> *keys = @[@"creative", @"creative_id", @"creativeid", @"crid", @"ad_id", @"adid", @"campaign_id", @"campaignid", @"asset_id", @"assetid"];

    for (NSString *raw in urls) {
        if (![raw isKindOfClass:[NSString class]] || raw.length == 0) continue;
        NSURLComponents *components = [NSURLComponents componentsWithString:raw];
        for (NSURLQueryItem *item in components.queryItems ?: @[]) {
            NSString *name = item.name.lowercaseString;
            if (![keys containsObject:name]) continue;
            NSString *value = item.value ?: @"";
            if (value.length >= 3 && value.length <= 160) [values addObject:value];
        }

        NSError *error = nil;
        NSRegularExpression *uuidRX = [NSRegularExpression regularExpressionWithPattern:@"(?i)(?:^|[^0-9a-f])([0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})(?:$|[^0-9a-f])" options:0 error:&error];
        if (!error) {
            NSArray<NSTextCheckingResult *> *matches = [uuidRX matchesInString:raw options:0 range:NSMakeRange(0, raw.length)];
            for (NSTextCheckingResult *match in matches) {
                if (match.numberOfRanges < 2) continue;
                NSString *value = [raw substringWithRange:[match rangeAtIndex:1]];
                if (value.length) [values addObject:value];
                if (values.count >= 8) break;
            }
        }
        if (values.count >= 8) break;
    }

    NSArray<NSString *> *array = values.array;
    return array.count > 8 ? [array subarrayWithRange:NSMakeRange(0, 8)] : array;
}

static NSString *AddSpeedHackFNV1a64(NSString *value)
{
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    const unsigned char *bytes = data.bytes;
    uint64_t hash = UINT64_C(14695981039346656037);
    for (NSUInteger i = 0; i < data.length; i++) {
        hash ^= (uint64_t)bytes[i];
        hash *= UINT64_C(1099511628211);
    }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)hash];
}

static NSDictionary *AddSpeedHackIdentityFromSnapshot(NSDictionary *snapshot, NSString *nativeURL)
{
    NSMutableArray<NSString *> *rawURLs = [NSMutableArray array];
    NSString *pageURL = [snapshot[@"page_url"] isKindOfClass:[NSString class]] ? snapshot[@"page_url"] : @"";
    if (pageURL.length) [rawURLs addObject:pageURL];
    if (nativeURL.length) [rawURLs addObject:nativeURL];

    NSMutableArray<NSString *> *videoParts = [NSMutableArray array];
    NSArray *videos = [snapshot[@"videos"] isKindOfClass:[NSArray class]] ? snapshot[@"videos"] : @[];
    for (NSDictionary *video in videos) {
        if (![video isKindOfClass:[NSDictionary class]]) continue;
        NSString *src = [video[@"src"] isKindOfClass:[NSString class]] ? video[@"src"] : @"";
        if (src.length) [rawURLs addObject:src];
        NSString *normalized = AddSpeedHackNormalizedIdentityURL(src);
        NSNumber *duration = [video[@"duration"] isKindOfClass:[NSNumber class]] ? video[@"duration"] : nil;
        NSInteger roundedDuration = duration ? (NSInteger)llround(duration.doubleValue) : -1;
        [videoParts addObject:[NSString stringWithFormat:@"%@|%ld", normalized, (long)roundedDuration]];
    }

    NSMutableArray<NSString *> *iframeParts = [NSMutableArray array];
    NSArray *iframes = [snapshot[@"iframes"] isKindOfClass:[NSArray class]] ? snapshot[@"iframes"] : @[];
    for (NSDictionary *iframe in iframes) {
        if (![iframe isKindOfClass:[NSDictionary class]]) continue;
        NSString *src = [iframe[@"src"] isKindOfClass:[NSString class]] ? iframe[@"src"] : @"";
        NSString *child = [iframe[@"child_url"] isKindOfClass:[NSString class]] ? iframe[@"child_url"] : @"";
        if (src.length) [rawURLs addObject:src];
        if (child.length) [rawURLs addObject:child];
        NSString *part = AddSpeedHackNormalizedIdentityURL(src.length ? src : child);
        if (part.length) [iframeParts addObject:part];
    }

    NSString *network = AddSpeedHackAdNetworkCandidate(rawURLs);
    NSArray<NSString *> *creativeIDs = AddSpeedHackCreativeIDCandidates(rawURLs);
    NSString *normalizedPage = AddSpeedHackNormalizedIdentityURL(pageURL.length ? pageURL : nativeURL);

    [videoParts sortUsingSelector:@selector(compare:)];
    [iframeParts sortUsingSelector:@selector(compare:)];
    NSString *identityMaterial = [NSString stringWithFormat:@"network=%@;page=%@;videos=%@;iframes=%@;creative=%@",
                                  network,
                                  normalizedPage,
                                  [videoParts componentsJoinedByString:@","],
                                  [iframeParts componentsJoinedByString:@","],
                                  [creativeIDs componentsJoinedByString:@","]];
    NSString *fingerprint = AddSpeedHackFNV1a64(identityMaterial);

    NSString *quality = @"low";
    if (videoParts.count > 0 && ![network isEqualToString:@"unknown"]) quality = @"high";
    else if (videoParts.count > 0 || iframeParts.count > 0 || creativeIDs.count > 0) quality = @"medium";

    return @{
        @"ad_fingerprint": fingerprint,
        @"optimization_profile_key": [@"ad_" stringByAppendingString:fingerprint],
        @"ad_network_candidate": network,
        @"fingerprint_quality": quality,
        @"creative_id_candidates": creativeIDs,
        @"fingerprint_page": normalizedPage,
        @"fingerprint_video_parts": videoParts,
        @"fingerprint_iframe_parts": iframeParts
    };
}



static void AddSpeedHackWriteLogToPath(NSDictionary *fields, NSString *path)
{
    if (![fields isKindOfClass:[NSDictionary class]] || path.length == 0) return;

    NSMutableDictionary *record = [NSMutableDictionary dictionaryWithDictionary:fields];
    record[@"timestamp"] = AddSpeedHackTimestamp();
    record[@"version"] = kAddSpeedHackVersion;

    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    if (bundleID.length > 0) record[@"bundle_id"] = bundleID;
    NSString *processName = NSProcessInfo.processInfo.processName;
    if (processName.length > 0) record[@"process"] = processName;

    dispatch_async(AddSpeedHackLogQueue(), ^{
        @autoreleasepool {
            NSData *json = [NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
            if (!json) return;
            NSString *directory = [path stringByDeletingLastPathComponent];
            [[NSFileManager defaultManager] createDirectoryAtPath:directory
                                      withIntermediateDirectories:YES
                                                       attributes:nil
                                                            error:nil];
            NSMutableData *line = [NSMutableData dataWithData:json];
            const char newline = '\n';
            [line appendBytes:&newline length:1];
            if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
                [line writeToFile:path atomically:YES];
                return;
            }
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
            if (!handle) return;
            @try {
                [handle seekToEndOfFile];
                [handle writeData:line];
                [handle closeFile];
            } @catch (__unused NSException *exception) {
                @try { [handle closeFile]; } @catch (__unused NSException *closeException) {}
            }
        }
    });
}

static const float kAVPlayerMultiplier = 600.0f;
static const double kHTML5PlaybackRate = 16.0;
static const double kVideoSeekStep = 0.75;
static const double kVideoSeekIntervalMs = 100.0;
static const double kPlayableTimerSpeed = 8.0;
static const BOOL kEnablePlayableCanvasPoke = YES;
static const double kPlayablePokeDelayMs = 1800.0;

static const NSTimeInterval kProbeDelays[] = {
    0.0, 0.5, 1.0, 2.0, 3.0, 5.0, 8.0, 12.0, 18.0, 25.0
};
static const NSUInteger kProbeDelayCount =
    sizeof(kProbeDelays) / sizeof(kProbeDelays[0]);

static NSString *AdSpeedHTML5Script(void)
{
    return [NSString stringWithFormat:
        @"(function(){"
        "try{"
        "var VIDEO_RATE=%0.3f;"
        "var SEEK_STEP=%0.3f;"
        "var SEEK_INTERVAL=%0.3f;"
        "var TIMER_SPEED=%0.3f;"
        "var MINIMUM_REAL_MS=25000;"
        // v1.12.0 experiments (see NOTES.md): AppLovin video pacing and playable game-time scaling.
        "var PACE_REAL_MS=25000;"
        "var PLAYABLE_TIME_SCALE=4;"
        "var ENABLE_POKE=%@;"
        "var POKE_DELAY=%0.3f;"
        "var KEY='__adspeed_runtime_v2';"
        "var DKEY='__ash_diag_v180';"
        "function ashPush(kind,data){try{"
        "if(!window[DKEY])window[DKEY]={seq:0,events:[]};"
        "var st=window[DKEY];var ev={seq:++st.seq,kind:String(kind||''),wall_ms:Date.now()};"
        "if(data&&typeof data==='object'){for(var k in data){try{var v=data[k];if(v!==undefined&&v!==null)ev[k]=String(v).slice(0,240);}catch(e){}}}"
        "st.events.push(ev);if(st.events.length>160)st.events.splice(0,st.events.length-160);"
        "}catch(e){}}"
        "function installAsyncDiagnostics(){try{"
        "if(window.__ash_async_diag_installed)return;window.__ash_async_diag_installed=true;"
        "ashPush('diag_installed',{href:String(location.href||'')});"
        "document.addEventListener('visibilitychange',function(){ashPush('visibilitychange',{state:document.visibilityState,hidden:document.hidden});},true);"
        "window.addEventListener('pagehide',function(e){ashPush('pagehide',{persisted:!!e.persisted});},true);"
        "window.addEventListener('pageshow',function(e){ashPush('pageshow',{persisted:!!e.persisted});},true);"
        "window.addEventListener('message',function(e){var d='';try{d=typeof e.data==='string'?e.data:JSON.stringify(e.data);}catch(x){d=String(e.data);}ashPush('message_received',{origin:e.origin||'',data:d||''});},true);"
        "document.addEventListener('ended',function(e){if(isVideo(e.target))ashPush('video_ended',{src:e.target.currentSrc||e.target.src||'',duration:e.target.duration||0});},true);"
        "document.addEventListener('playing',function(e){if(isVideo(e.target))ashPush('video_playing',{src:e.target.currentSrc||e.target.src||'',current:e.target.currentTime||0});},true);"
        "try{var of=window.fetch;if(of){window.fetch=function(){var u='';try{u=String(arguments[0]&&arguments[0].url||arguments[0]||'');}catch(e){}ashPush('fetch_start',{url:u});var r=of.apply(this,arguments);try{r.then(function(x){ashPush('fetch_done',{url:u,status:x&&x.status});},function(x){ashPush('fetch_error',{url:u,error:x});});}catch(e){}return r;};}}catch(e){}"
        "try{var xo=XMLHttpRequest.prototype.open,xs=XMLHttpRequest.prototype.send;XMLHttpRequest.prototype.open=function(m,u){this.__ash_m=m;this.__ash_u=u;return xo.apply(this,arguments);};XMLHttpRequest.prototype.send=function(){var x=this;ashPush('xhr_start',{method:x.__ash_m||'',url:x.__ash_u||''});x.addEventListener('loadend',function(){ashPush('xhr_done',{method:x.__ash_m||'',url:x.__ash_u||'',status:x.status});},{once:true});return xs.apply(this,arguments);};}catch(e){}"
        "try{if(window.PerformanceObserver){var po=new PerformanceObserver(function(list){var es=list.getEntries();for(var i=0;i<es.length;i++){var x=es[i];ashPush('resource',{name:x.name||'',initiator:x.initiatorType||'',duration:Math.round(x.duration||0)});}});po.observe({entryTypes:['resource']});}}catch(e){}"
        "}catch(e){}}"

        "function isVideo(v){"
        "return !!v && String(v.tagName).toUpperCase()==='VIDEO';"
        "}"

        // v1.11.0 diagnostic-only: pass-through counters for timing APIs. They never change
        // delays, return values, or call order; they only count calls and record delays.
        "function ashMakeTiming(w,wrapDate,allowWarp){try{"
        "if(w.__ash_timing)return w.__ash_timing;"
        "var T={installed_wall_ms:Date.now(),installed_perf_ms:-1,ready_state:'',raf:0,perf_now:0,date_now:0,st:0,si:0,st_accel:0,si_accel:0,d_le20:0,d_le100:0,d_le1000:0,d_le5000:0,d_gt5000:0,max_delay:0,long_delays:[]};"
        "try{T.installed_perf_ms=(w.performance&&w.performance.now)?Math.round(w.performance.now()):-1;}catch(e){}"
        "try{T.ready_state=String((w.document&&w.document.readyState)||'');}catch(e){}"
        "w.__ash_timing=T;"
        // Game-time warp: virtual = base + (real - realBase) * scale. Scale stays 1 (pure pass-through)
        // unless T.setScale() is called; only playable iframes ever call it (wrapDate === true).
        "var pf=null,opn=null,D=null,odn=null;"
        "try{pf=w.performance;opn=pf&&pf.now;}catch(e){}"
        "try{D=w.Date;odn=D&&D.now;}catch(e){}"
        "var W={scale:1,rp0:0,vp0:0,rd0:0,vd0:0};"
        "function vperf(r){return W.scale===1&&W.rp0===W.vp0?r:W.vp0+(r-W.rp0)*W.scale;}"
        "function vdate(r){return W.scale===1&&W.rd0===W.vd0?r:W.vd0+(r-W.rd0)*W.scale;}"
        "T.time_scale=1;T.time_scale_changes=[];"
        "T.setScale=function(sc,why){try{if(!(wrapDate||allowWarp)||!(sc>0)||sc===W.scale)return;var rp=opn?opn.call(pf):0,rd=odn?odn.call(D):0;W.vp0=vperf(rp);W.vd0=vdate(rd);W.rp0=rp;W.rd0=rd;W.scale=sc;T.time_scale=sc;if(T.time_scale_changes.length<10)T.time_scale_changes.push({scale:sc,why:String(why||''),at:Date.now()});}catch(e){}};"
        "try{var oraf=w.requestAnimationFrame;if(oraf){var nraf=function(cb){T.raf++;if(typeof cb!=='function')return oraf.call(w,cb);return oraf.call(w,function(ts){return cb(vperf(ts));});};nraf.__ash=1;w.requestAnimationFrame=nraf;}}catch(e){}"
        "try{if(opn){var npn=function(){T.perf_now++;return vperf(opn.call(pf));};npn.__ash=1;pf.now=npn;}}catch(e){}"
        "if(wrapDate){try{if(odn){var ndn=function(){T.date_now++;return Math.floor(vdate(odn.call(D)));};ndn.__ash=1;D.now=ndn;}}catch(e){}}"
        "return T;"
        "}catch(e){return null;}}"
        "function ashNoteDelay(T,kind,d,acc){try{"
        "if(!T)return;"
        "if(kind==='st'){T.st++;if(acc)T.st_accel++;}else{T.si++;if(acc)T.si_accel++;}"
        "if(d<=20)T.d_le20++;else if(d<=100)T.d_le100++;else if(d<=1000)T.d_le1000++;else if(d<=5000)T.d_le5000++;else T.d_gt5000++;"
        "if(d>T.max_delay)T.max_delay=d;"
        "if(d>1000&&T.long_delays.length<40)T.long_delays.push({k:kind,d:Math.round(d),at:Date.now()});"
        "}catch(e){}}"

        "function problemMarkerInDocument(d){"
        "try{if(!d)return '';var ss=d.querySelectorAll('[src]');for(var i=0;i<ss.length;i++){var u=String(ss[i].currentSrc||ss[i].src||ss[i].getAttribute('src')||'').toLowerCase();if(u.indexOf('oe8f937c_')>=0)return 'gossip_harbor_family';if(u.indexOf('o9147b6a_')>=0)return 'voidpet_family';if(u.indexOf('o6b5ee74_')>=0)return 'meje_kyodan_family';}}catch(e){}return '';}"
        "function problemFamilyPresent(){try{var f=problemMarkerInDocument(document);if(f)return f;var fs=document.querySelectorAll('iframe');for(var i=0;i<fs.length;i++){try{f=problemMarkerInDocument(fs[i].contentDocument);if(f)return f;}catch(e){}}}catch(e){}return '';}"
        "function refreshMinimumRealTime(){try{var fam=problemFamilyPresent();if(fam&&!window.__ash_minimum_real_started_ms){window.__ash_minimum_real_started_ms=Date.now();window.__ash_minimum_real_family=fam;ashPush('minimum_real_time_started',{family:fam,minimum_ms:MINIMUM_REAL_MS});}var st=Number(window.__ash_minimum_real_started_ms||0);if(!(st>0))return false;var waiting=(Date.now()-st)<MINIMUM_REAL_MS;if(!waiting&&!window.__ash_minimum_real_released){window.__ash_minimum_real_released=true;ashPush('minimum_real_time_released',{family:window.__ash_minimum_real_family||'',elapsed_ms:Date.now()-st});}return waiting;}catch(e){return false;}}"
        // v1.13.0: AppLovin caches creatives as local files, so also match the AppLovin page path (/tmp/al/<id>.html).
        "function pacedMarkerInDocument(d){try{if(!d)return '';var vs=d.querySelectorAll('video');if(!vs.length)return '';var page=String(location.href||'');if(/\\/tmp\\/al\\/[^\\/]+\\.html/i.test(page))return 'applovin_video';for(var i=0;i<vs.length;i++){var u=String(vs[i].currentSrc||vs[i].src||'').toLowerCase();if(u.indexOf('applovin.com/')>=0)return 'applovin_video';}}catch(e){}return '';}"
        "function refreshPacing(){try{if(!window.__ash_pace_started_ms){var fam=pacedMarkerInDocument(document);if(!fam)return false;window.__ash_pace_started_ms=Date.now();window.__ash_pace_family=fam;ashPush('paced_playback_started',{family:fam,pace_ms:PACE_REAL_MS});}var el=Date.now()-Number(window.__ash_pace_started_ms);var on=el<PACE_REAL_MS;if(!on&&!window.__ash_pace_released){window.__ash_pace_released=true;ashPush('paced_playback_released',{family:window.__ash_pace_family||'',elapsed_ms:el});}return on;}catch(e){return false;}}"
        // Rate that makes the remaining media finish when the pacing window ends (1x..VIDEO_RATE).
        "function pacedRate(v){try{var left=Number(v.duration)-Number(v.currentTime);var wall=(PACE_REAL_MS-(Date.now()-Number(window.__ash_pace_started_ms)))/1000;if(!isFinite(left)||left<=0||!(wall>0))return VIDEO_RATE;var r=left/wall;if(!isFinite(r))return VIDEO_RATE;r=Math.ceil(r*4)/4;return Math.max(1,Math.min(VIDEO_RATE,r));}catch(e){return VIDEO_RATE;}}"
        "function targetRate(v){if(problemTailActive(v))return 1.0;if(refreshPacing()){var r=pacedRate(v);v.__ash_paced_rate=r;return r;}return VIDEO_RATE;}"
        "function accelerationEnabled(){refreshMinimumRealTime();return true;}"

        "function problemTailActive(v){"
        "try{"
        "var tail=Number(window.__ash_problem_tail_seconds||0);"
        "if(!(tail>0))return false;"
        "var d=Number(v.duration||0),t=Number(v.currentTime||0);"
        "return isFinite(d)&&d>0&&isFinite(t)&&(d-t)<=tail;"
        "}catch(e){return false;}"
        "}"

        "function applyVideo(v){"
        "if(!isVideo(v))return;"
        "var target=targetRate(v);"
        "try{v.defaultPlaybackRate=target;}catch(e){}"
        "try{"
        "if(Math.abs((v.playbackRate||1)-target)>0.001){"
        "v.playbackRate=target;"
        "}"
        "}catch(e){}"
        "}"

        "function scan(root){"
        "try{"
        "if(!root)return;"
        "if(root.nodeType===1 && isVideo(root))applyVideo(root);"
        "if(root.querySelectorAll){"
        "var vs=root.querySelectorAll('video');"
        "for(var i=0;i<vs.length;i++)applyVideo(vs[i]);"
        "}"
        "}catch(e){}"
        "}"

        "function installVideoSeekBoost(){"
        "if(window.__adspeed_seek_timer)return;"
        "window.__adspeed_seek_timer=window.setInterval(function(){"
        "try{"
        "if(!accelerationEnabled()){scan(document);return;}"
        "var vs=document.querySelectorAll('video');"
        "var minWait=refreshMinimumRealTime();"
        "var pacing=refreshPacing();"
        "for(var i=0;i<vs.length;i++){"
        "var v=vs[i];"
        // v1.12.0 fix: a video paused by the minimum-real-time hold is resumed once the hold ends.
        "if(v.__ash_held&&!minWait){v.__ash_held=false;ashPush('held_video_resumed',{src:v.currentSrc||v.src||'',current:v.currentTime||0});try{v.play();}catch(e){}}"
        "if(v.paused||v.ended)continue;"
        "if(!isFinite(v.duration)||v.duration<=0)continue;"
        "if(problemTailActive(v)){applyVideo(v);continue;}"
        "if(pacing){applyVideo(v);continue;}"
        "var tail=Number(window.__ash_problem_tail_seconds||0);"
        "var safeEnd=Math.max(0,v.duration-(minWait?2.0:0.35));"
        "if(tail>0)safeEnd=Math.min(safeEnd,Math.max(0,v.duration-tail));"
        "if(v.currentTime>=safeEnd){if(minWait){v.__ash_held=true;try{v.pause();}catch(e){}continue;}try{if(v.paused)v.play();}catch(e){}continue;}"
        "var next=Math.min(v.currentTime+SEEK_STEP,safeEnd);"
        "if(next>v.currentTime)v.currentTime=next;"
        "}"
        "}catch(e){}"
        "},SEEK_INTERVAL);"
        "}"

        "function installTimerAcceleration(){"
        "if(window.__adspeed_timers_installed)return;"
        "window.__adspeed_timers_installed=true;"
        "var nativeSetTimeout=window.setTimeout.bind(window);"
        "var nativeSetInterval=window.setInterval.bind(window);"
        "window.__adspeed_nativeSetTimeout=nativeSetTimeout;"
        "window.__adspeed_nativeSetInterval=nativeSetInterval;"

        "window.setTimeout=function(fn,delay){"
        "var args=Array.prototype.slice.call(arguments,2);"
        "var d=Number(delay);"
        "if(!isFinite(d))d=0;"
        "var acc=accelerationEnabled()&&d>20;"
        "ashNoteDelay(window.__ash_timing,'st',d,acc);"
        "if(acc)d=Math.max(4,d/TIMER_SPEED);"
        "return nativeSetTimeout(function(){"
        "if(typeof fn==='function')return fn.apply(window,args);"
        "try{return (0,eval)(String(fn));}catch(e){}"
        "},d);"
        "};"
        "window.setTimeout.__ash=1;"

        "window.setInterval=function(fn,delay){"
        "var args=Array.prototype.slice.call(arguments,2);"
        "var d=Number(delay);"
        "if(!isFinite(d))d=0;"
        "var acc=accelerationEnabled()&&d>20;"
        "ashNoteDelay(window.__ash_timing,'si',d,acc);"
        "if(acc)d=Math.max(8,d/TIMER_SPEED);"
        "return nativeSetInterval(function(){"
        "if(typeof fn==='function')return fn.apply(window,args);"
        "try{return (0,eval)(String(fn));}catch(e){}"
        "},d);"
        "};"
        "window.setInterval.__ash=1;"
        "}"

        "function findPlayableCanvas(){"
        "try{"
        "var cs=document.querySelectorAll('canvas');"
        "var best=null,bestArea=0;"
        "for(var i=0;i<cs.length;i++){"
        "var c=cs[i];"
        "var r=c.getBoundingClientRect();"
        "var area=Math.max(0,r.width)*Math.max(0,r.height);"
        "if(area>bestArea && r.width>=120 && r.height>=120){"
        "best=c;bestArea=area;"
        "}"
        "}"
        "return best;"
        "}catch(e){return null;}"
        "}"

        "function pokePlayableCanvas(){"
        "if(!ENABLE_POKE||window.__adspeed_canvas_poked)return;if(!accelerationEnabled()){var gt=window.__adspeed_nativeSetTimeout||window.setTimeout;gt(pokePlayableCanvas,250);return;}"
        "try{"
        "if(document.querySelector('video'))return;"
        "var c=findPlayableCanvas();"
        "if(!c)return;"
        "window.__adspeed_canvas_poked=true;"
        "var r=c.getBoundingClientRect();"
        "var x=r.left+r.width*0.5;"
        "var y=r.top+r.height*0.5;"
        "var common={bubbles:true,cancelable:true,clientX:x,clientY:y,screenX:x,screenY:y};"
        "try{c.dispatchEvent(new PointerEvent('pointerdown',Object.assign({pointerId:1,pointerType:'touch',isPrimary:true},common)));}catch(e){}"
        "try{c.dispatchEvent(new MouseEvent('mousedown',common));}catch(e){}"
        "try{c.dispatchEvent(new PointerEvent('pointerup',Object.assign({pointerId:1,pointerType:'touch',isPrimary:true},common)));}catch(e){}"
        "try{c.dispatchEvent(new MouseEvent('mouseup',common));}catch(e){}"
        "try{c.dispatchEvent(new MouseEvent('click',common));}catch(e){}"
        "}catch(e){}"
        "}"

        "function installSameOriginFrameAcceleration(f){"
        "try{"
        "var w=f.contentWindow,d=f.contentDocument;if(!w||!d)return false;"
        "if(w.__adspeed_iframe_runtime_v1)return true;w.__adspeed_iframe_runtime_v1=true;"
        "var T=ashMakeTiming(w,true,true);"
        "try{ashPush('iframe_accel_installed',{href:String(w.location.href||''),installed_perf_ms:T?T.installed_perf_ms:-1,ready_state:T?T.ready_state:''});}catch(e){}"
        "var nativeTO=w.setTimeout.bind(w),nativeIV=w.setInterval.bind(w);"
        "w.setTimeout=function(fn,delay){var args=Array.prototype.slice.call(arguments,2),x=Number(delay);if(!isFinite(x))x=0;var acc=accelerationEnabled()&&x>20;ashNoteDelay(T,'st',x,acc);if(acc)x=Math.max(4,x/TIMER_SPEED);return nativeTO(function(){if(typeof fn==='function')return fn.apply(w,args);try{return w.eval(String(fn));}catch(e){}},x);};"
        "w.setTimeout.__ash=1;"
        "w.setInterval=function(fn,delay){var args=Array.prototype.slice.call(arguments,2),x=Number(delay);if(!isFinite(x))x=0;var acc=accelerationEnabled()&&x>20;ashNoteDelay(T,'si',x,acc);if(acc)x=Math.max(8,x/TIMER_SPEED);return nativeIV(function(){if(typeof fn==='function')return fn.apply(w,args);try{return w.eval(String(fn));}catch(e){}},x);};"
        "w.setInterval.__ash=1;"
        "function childVideo(v){try{if(!v||String(v.tagName).toUpperCase()!=='VIDEO')return;var rr=accelerationEnabled()?VIDEO_RATE:1.0;v.defaultPlaybackRate=rr;if(Math.abs((v.playbackRate||1)-rr)>0.001)v.playbackRate=rr;}catch(e){}}"
        "function childScan(root){try{if(!root)return;if(root.nodeType===1&&String(root.tagName).toUpperCase()==='VIDEO')childVideo(root);if(root.querySelectorAll){var vs=root.querySelectorAll('video');for(var i=0;i<vs.length;i++)childVideo(vs[i]);var fs=root.querySelectorAll('iframe');for(var j=0;j<fs.length;j++)installSameOriginFrameAcceleration(fs[j]);}}catch(e){}}"
        "childScan(d);"
        "try{d.addEventListener('play',function(e){childVideo(e.target);},true);d.addEventListener('playing',function(e){childVideo(e.target);},true);d.addEventListener('loadedmetadata',function(e){childVideo(e.target);},true);}catch(e){}"
        "try{new w.MutationObserver(function(rs){for(var i=0;i<rs.length;i++){var ns=rs[i].addedNodes||[];for(var j=0;j<ns.length;j++)childScan(ns[j]);}}).observe(d.documentElement||d,{childList:true,subtree:true});}catch(e){}"
        "w.__adspeed_iframe_warp_timer=nativeIV(function(){try{if(!T||!T.setScale)return;var nc=d.querySelectorAll('canvas').length,nv=d.querySelectorAll('video').length;var want=(nc>0&&nv===0)?PLAYABLE_TIME_SCALE:1;if(want!==T.time_scale){T.setScale(want,nc>0&&nv===0?'canvas_without_video':'video_present');ashPush('playable_time_scale',{href:String(w.location.href||''),scale:want,canvas:nc,video:nv});}}catch(e){}},250);"
        "w.__adspeed_iframe_seek_timer=nativeIV(function(){try{if(!accelerationEnabled()){childScan(d);return;}var vs=d.querySelectorAll('video');for(var i=0;i<vs.length;i++){var v=vs[i];childVideo(v);if(v.paused||v.ended||!isFinite(v.duration)||v.duration<=0)continue;var safeEnd=Math.max(0,v.duration-0.35);if(v.currentTime<safeEnd)v.currentTime=Math.min(v.currentTime+SEEK_STEP,safeEnd);}}catch(e){}},SEEK_INTERVAL);"
        "try{var cs=d.querySelectorAll('canvas'),best=null,area=0;for(var i=0;i<cs.length;i++){var r=cs[i].getBoundingClientRect(),a=Math.max(0,r.width)*Math.max(0,r.height);if(a>area&&r.width>=120&&r.height>=120){best=cs[i];area=a;}}if(ENABLE_POKE&&best){nativeTO(function iframePoke(){if(!accelerationEnabled()){nativeTO(iframePoke,250);return;}try{var r=best.getBoundingClientRect(),x=r.left+r.width*0.5,y=r.top+r.height*0.5,c={bubbles:true,cancelable:true,clientX:x,clientY:y};try{best.dispatchEvent(new w.MouseEvent('mousedown',c));}catch(e){}try{best.dispatchEvent(new w.MouseEvent('mouseup',c));}catch(e){}try{best.dispatchEvent(new w.MouseEvent('click',c));}catch(e){}}catch(e){}},POKE_DELAY);}}catch(e){}"
        "return true;"
        "}catch(e){return false;}"
        "}"
        "function scanSameOriginFrames(){try{var fs=document.querySelectorAll('iframe');for(var i=0;i<fs.length;i++)installSameOriginFrameAcceleration(fs[i]);}catch(e){}refreshTopTimeScale();}"
        // v1.13.0 experiment: AppLovin's playable timer runs in the top document on performance.now,
        // so scale the top clock too while a scaled playable iframe is shown and no top video is playing.
        "function refreshTopTimeScale(){try{var T=window.__ash_timing;if(!T||!T.setScale)return;var any=false,fs=document.querySelectorAll('iframe');for(var i=0;i<fs.length;i++){try{var t=fs[i].contentWindow&&fs[i].contentWindow.__ash_timing;if(t&&t.time_scale>1){any=true;break;}}catch(e){}}var vplay=false,vs=document.querySelectorAll('video');for(var j=0;j<vs.length;j++){var v=vs[j];if(!v.paused&&!v.ended){vplay=true;break;}}var want=(any&&!vplay)?PLAYABLE_TIME_SCALE:1;if(want!==T.time_scale){T.setScale(want,any?(vplay?'top_video_playing':'playable_iframe_scaled'):'no_scaled_iframe');ashPush('top_time_scale',{scale:want,playable_iframe_scaled:any,top_video_playing:vplay});}}catch(e){}}"

        "if(!window[KEY]){"
        "window[KEY]=true;"
        "installAsyncDiagnostics();"
        // Top document: Date.now is never wrapped (this script measures real time with it);
        // performance.now and rAF timestamps can be scaled while a playable iframe is scaled.
        "ashMakeTiming(window,false,true);"
        "refreshMinimumRealTime();"
        "installTimerAcceleration();"
        "installVideoSeekBoost();"
        "scanSameOriginFrames();"
        "try{var siv=window.__adspeed_nativeSetInterval||window.setInterval;window.__adspeed_iframe_scan_timer=siv(scanSameOriginFrames,250);}catch(e){}"

        "var events=['play','playing','loadedmetadata','loadeddata','canplay','canplaythrough'];"
        "for(var i=0;i<events.length;i++){"
        "document.addEventListener(events[i],function(e){applyVideo(e.target);},true);"
        "}"

        "document.addEventListener('ratechange',function(e){"
        "var v=e.target;"
        "if(!isVideo(v))return;"
        "try{"
        "var target=targetRate(v);"
        "if(Math.abs((v.playbackRate||1)-target)>0.05){"
        "var st=window.__adspeed_nativeSetTimeout||window.setTimeout;"
        "st(function(){applyVideo(v);},0);"
        "}"
        "}catch(err){}"
        "},true);"

        "try{"
        "new MutationObserver(function(records){"
        "for(var i=0;i<records.length;i++){"
        "var nodes=records[i].addedNodes||[];"
        "for(var j=0;j<nodes.length;j++)scan(nodes[j]);"
        "}"
        "}).observe(document.documentElement||document,{childList:true,subtree:true});"
        "}catch(e){}"

        "window.__adspeed_scan=function(){scan(document);};"
        "window.__adspeed_apply_problem_tail=function(){scan(document);};"
        "var st=window.__adspeed_nativeSetTimeout||window.setTimeout;"
        "st(pokePlayableCanvas,POKE_DELAY);"
        "}"

        "if(window.__adspeed_scan)window.__adspeed_scan();"
        "return true;"
        "}catch(e){"
        "return false;"
        "}"
        "})();",
        kHTML5PlaybackRate,
        kVideoSeekStep,
        kVideoSeekIntervalMs,
        kPlayableTimerSpeed,
        kEnablePlayableCanvasPoke ? @"true" : @"false",
        kPlayablePokeDelayMs
    ];
}

static NSString *AdSpeedDiagnosticScript(void)
{
    return @"(function(){"
    "try{"
    "function ashTimingSnapshot(w){try{var t=w&&w.__ash_timing;if(!t)return null;return {"
    "installed_wall_ms:t.installed_wall_ms,installed_perf_ms:t.installed_perf_ms,ready_state:t.ready_state,"
    "raf:t.raf,perf_now:t.perf_now,date_now:t.date_now,set_timeout:t.st,set_interval:t.si,set_timeout_accelerated:t.st_accel,set_interval_accelerated:t.si_accel,"
    "delay_le20:t.d_le20,delay_le100:t.d_le100,delay_le1000:t.d_le1000,delay_le5000:t.d_le5000,delay_gt5000:t.d_gt5000,max_delay:t.max_delay,long_delays:t.long_delays.slice(-40),"
    "now_perf_ms:(function(){try{return Math.round(w.performance.now());}catch(e){return -1;}})(),"
    "set_timeout_wrapped:!!(w.setTimeout&&w.setTimeout.__ash),set_interval_wrapped:!!(w.setInterval&&w.setInterval.__ash),"
    "time_scale:t.time_scale||1,time_scale_changes:t.time_scale_changes||[],"
    "raf_wrapped:!!(w.requestAnimationFrame&&w.requestAnimationFrame.__ash),perf_now_wrapped:!!(w.performance&&w.performance.now&&w.performance.now.__ash)"
    "};}catch(e){return {timing_error:String(e)};}}"
    "var videos=[];"
    "var vs=document.querySelectorAll('video');"
    "for(var i=0;i<vs.length;i++){"
    "var v=vs[i];"
    "try{"
    "if(!v.__ash_diag){"
    "var now=Date.now();"
    "v.__ash_diag={timeupdate:0,progress:0,ended:0,q25:false,q50:false,q75:false,q95:false,observed_ms:now,play_ms:(!v.paused?now:null),q25_ms:null,q50_ms:null,q75_ms:null,q95_ms:null,ended_ms:null};"
    "v.addEventListener('playing',function(){try{var s=this.__ash_diag;if(s&&s.play_ms===null)s.play_ms=Date.now();}catch(e){}},true);"
    "v.addEventListener('timeupdate',function(){try{var s=this.__ash_diag;if(!s)return;s.timeupdate++;var d=Number(this.duration||0),t=Number(this.currentTime||0);if(d>0&&isFinite(d)){var p=t/d,base=(s.play_ms===null?s.observed_ms:s.play_ms),n=Date.now();if(p>=0.25&&!s.q25){s.q25=true;s.q25_ms=n-base;}if(p>=0.50&&!s.q50){s.q50=true;s.q50_ms=n-base;}if(p>=0.75&&!s.q75){s.q75=true;s.q75_ms=n-base;}if(p>=0.95&&!s.q95){s.q95=true;s.q95_ms=n-base;}}}catch(e){}},true);"
    "v.addEventListener('progress',function(){try{if(this.__ash_diag)this.__ash_diag.progress++;}catch(e){}},true);"
    "v.addEventListener('ended',function(){try{var s=this.__ash_diag;if(!s)return;s.ended++;if(s.ended_ms===null){var base=(s.play_ms===null?s.observed_ms:s.play_ms);s.ended_ms=Date.now()-base;}}catch(e){}},true);"
    "}"
    "}catch(e){}"
    "var ds=null;try{ds=v.__ash_diag||null;}catch(e){}"
    "videos.push({"
    "src:String(v.currentSrc||v.src||''),"
    "duration:(isFinite(v.duration)?Number(v.duration):null),"
    "currentTime:(isFinite(v.currentTime)?Number(v.currentTime):null),"
    "playbackRate:(isFinite(v.playbackRate)?Number(v.playbackRate):null),"
    "ash_tail_active:(function(){try{var tail=Number(window.__ash_problem_tail_seconds||0),d=Number(v.duration||0),t=Number(v.currentTime||0);return tail>0&&d>0&&isFinite(d)&&isFinite(t)&&(d-t)<=tail;}catch(e){return false;}})(),"
    "paused:!!v.paused,"
    "ended:!!v.ended,"
    "diag_timeupdate_count:ds?Number(ds.timeupdate||0):0,"
    "diag_progress_count:ds?Number(ds.progress||0):0,"
    "diag_ended_count:ds?Number(ds.ended||0):0,"
    "diag_q25_reached:ds?!!ds.q25:false,"
    "diag_q50_reached:ds?!!ds.q50:false,"
    "diag_q75_reached:ds?!!ds.q75:false,"
    "diag_q95_reached:ds?!!ds.q95:false,"
    "diag_observed_wall_seconds:ds?((Date.now()-ds.observed_ms)/1000):null,"
    "diag_q25_wall_seconds:(ds&&ds.q25_ms!==null)?(ds.q25_ms/1000):null,"
    "diag_q50_wall_seconds:(ds&&ds.q50_ms!==null)?(ds.q50_ms/1000):null,"
    "diag_q75_wall_seconds:(ds&&ds.q75_ms!==null)?(ds.q75_ms/1000):null,"
    "diag_q95_wall_seconds:(ds&&ds.q95_ms!==null)?(ds.q95_ms/1000):null,"
    "diag_ended_wall_seconds:(ds&&ds.ended_ms!==null)?(ds.ended_ms/1000):null"
    "});"
    "}"
    "var canvasCount=0;"
    "try{canvasCount=document.querySelectorAll('canvas').length;}catch(e){}"
    "var iframeCount=0;"
    "var iframes=[];"
    "try{"
    "var fs=document.querySelectorAll('iframe');"
    "iframeCount=fs.length;"
    "for(var j=0;j<fs.length;j++){"
    "var f=fs[j],r=null;"
    "try{r=f.getBoundingClientRect();}catch(e){}"
    "var sameOrigin=false,crossOriginBlocked=false,childVideoCount=null,childCanvasCount=null,childIframeCount=null,childURL='',sandboxValue='',allowValue='';"
    "try{"
    "var d=f.contentDocument;"
    "if(d){"
    "sameOrigin=true;"
    "childVideoCount=d.querySelectorAll('video').length;"
    "childCanvasCount=d.querySelectorAll('canvas').length;"
    "childIframeCount=d.querySelectorAll('iframe').length;"
    "try{childURL=String(f.contentWindow.location.href||'');}catch(e){}"
    "}"
    "}catch(e){crossOriginBlocked=true;}"
    "try{sandboxValue=String(f.getAttribute('sandbox')||'');}catch(e){}"
    "try{allowValue=String(f.getAttribute('allow')||'');}catch(e){}"
    "iframes.push({"
    "src:String(f.src||''),"
    "same_origin:sameOrigin,"
    "cross_origin_blocked:crossOriginBlocked,"
    "child_url:childURL,"
    "sandbox:sandboxValue,"
    "allow:allowValue,"
    "visible:!!(r&&r.width>1&&r.height>1),"
    "child_video_count:childVideoCount,"
    "child_canvas_count:childCanvasCount,"
    "child_iframe_count:childIframeCount,"
    "timing:(function(){try{return sameOrigin?ashTimingSnapshot(f.contentWindow):null;}catch(e){return null;}})(),"
    "width:r?Number(r.width):null,"
    "height:r?Number(r.height):null"
    "});"
    "}"
    "}catch(e){}"
    "var iframeSameOriginCount=0,iframeCrossOriginCount=0,iframeVisibleCount=0,iframeChildVideoCount=0,iframeChildCanvasCount=0,iframeMaxVisibleAreaRatio=0,iframeAccelerationInstalledCount=0;"
    "var viewportWidth=0,viewportHeight=0;"
    "try{viewportWidth=Number(window.innerWidth||document.documentElement.clientWidth||0);viewportHeight=Number(window.innerHeight||document.documentElement.clientHeight||0);}catch(e){}"
    "try{for(var k=0;k<iframes.length;k++){var q=iframes[k];if(q.same_origin){iframeSameOriginCount++;try{var ff=fs[k];if(ff&&ff.contentWindow&&ff.contentWindow.__adspeed_iframe_runtime_v1)iframeAccelerationInstalledCount++;}catch(e){}}else iframeCrossOriginCount++;if(q.visible){iframeVisibleCount++;var vw=Math.max(0,viewportWidth),vh=Math.max(0,viewportHeight),iw=Math.max(0,Number(q.width||0)),ih=Math.max(0,Number(q.height||0));if(vw>0&&vh>0){var ar=Math.min(1,(iw*ih)/(vw*vh));if(ar>iframeMaxVisibleAreaRatio)iframeMaxVisibleAreaRatio=ar;}}if(Number(q.child_video_count||0)>0)iframeChildVideoCount+=Number(q.child_video_count||0);if(Number(q.child_canvas_count||0)>0)iframeChildCanvasCount+=Number(q.child_canvas_count||0);}}catch(e){}"
    "return {"
    "page_url:String(location.href||''),"
    "video_count:vs.length,"
    "canvas_count:canvasCount,"
    "iframe_count:iframeCount,"
    "iframe_same_origin_count:iframeSameOriginCount,"
    "iframe_cross_origin_count:iframeCrossOriginCount,"
    "iframe_visible_count:iframeVisibleCount,"
    "iframe_child_video_count:iframeChildVideoCount,"
    "iframe_child_canvas_count:iframeChildCanvasCount,"
    "iframe_max_visible_area_ratio:iframeMaxVisibleAreaRatio,"
    "iframe_acceleration_installed_count:iframeAccelerationInstalledCount,"
    "viewport_width:viewportWidth,"
    "viewport_height:viewportHeight,"
    "iframes:iframes,"
    "videos:videos,"
    "runtime_installed:!!window.__adspeed_runtime_v2,"
    "timer_acceleration_installed:!!window.__adspeed_timers_installed,"
    "problem_tail_seconds:Number(window.__ash_problem_tail_seconds||0),"
    "endcard_mode:!!window.__adspeed_endcard_mode,"
    "endcard_reason:String(window.__adspeed_endcard_reason||''),"
    "endcard_entered_epoch_ms:window.__adspeed_endcard_entered_ms?Number(window.__adspeed_endcard_entered_ms):null,"
    "minimum_real_time_detected:!!window.__ash_minimum_real_started_ms,"
    "minimum_real_time_family:String(window.__ash_minimum_real_family||''),"
    "minimum_real_time_seconds:25,"
    "minimum_real_time_waiting:(function(){try{var s=Number(window.__ash_minimum_real_started_ms||0);return s>0&&(Date.now()-s)<25000;}catch(e){return false;}})(),"
    "minimum_real_time_elapsed_seconds:(function(){try{var s=Number(window.__ash_minimum_real_started_ms||0);return s>0?Math.max(0,(Date.now()-s)/1000):null;}catch(e){return null;}})(),"
    "minimum_real_time_safe_to_close:(function(){try{var s=Number(window.__ash_minimum_real_started_ms||0);return s>0&&(Date.now()-s)>=25000;}catch(e){return false;}})(),"
    "minimum_real_time_started_epoch_ms:window.__ash_minimum_real_started_ms?Number(window.__ash_minimum_real_started_ms):null,"
    "video_seek_installed:!!window.__adspeed_seek_timer,"
    "canvas_poke_applied:!!window.__adspeed_canvas_poked,"
    "async_diag_seq:(window.__ash_diag_v180&&window.__ash_diag_v180.seq)||0,"
    "top_timing:ashTimingSnapshot(window),"
    "paced_family:String(window.__ash_pace_family||''),"
    "paced_started_epoch_ms:window.__ash_pace_started_ms?Number(window.__ash_pace_started_ms):null,"
    "paced_released:!!window.__ash_pace_released,"
    "document_visibility:String(document.visibilityState||''),"
    "async_diag_events:(window.__ash_diag_v180&&window.__ash_diag_v180.events)?window.__ash_diag_v180.events.slice(-80):[]"
    "};"
    "}catch(e){return {diagnostic_error:String(e)};}"
    "})();";
}

static const void *kAddSpeedHackWKHandledSurfaceKey = &kAddSpeedHackWKHandledSurfaceKey;
static const void *kAddSpeedHackWKSessionKey = &kAddSpeedHackWKSessionKey;
static const void *kAddSpeedHackWKLogStartedKey = &kAddSpeedHackWKLogStartedKey;
static const void *kAddSpeedHackWKLogPathKey = &kAddSpeedHackWKLogPathKey;
static const void *kAddSpeedHackWKWeakEvidenceKey = &kAddSpeedHackWKWeakEvidenceKey;
static const void *kAddSpeedHackWKParticipantKey = &kAddSpeedHackWKParticipantKey;
static const void *kAddSpeedHackAVLoggedKey = &kAddSpeedHackAVLoggedKey;
static const void *kAddSpeedHackWKLastFingerprintKey = &kAddSpeedHackWKLastFingerprintKey;
static const void *kAddSpeedHackWKLastAsyncDiagSeqKey = &kAddSpeedHackWKLastAsyncDiagSeqKey;
static const void *kAddSpeedHackWKCandidateStateKey = &kAddSpeedHackWKCandidateStateKey;

// v1.2.5: one parent ad session owns one log file. Individual WKWebViews join it.
static NSString *gAddSpeedHackAdSessionID = nil;
static NSString *gAddSpeedHackAdSessionLogPath = nil;
static NSString *gAddSpeedHackAdSessionConfidence = nil;
static NSUInteger gAddSpeedHackAdSessionWeakSourceCount = 0;
static NSTimeInterval gAddSpeedHackAdSessionLastEvidenceTime = 0;
static NSHashTable<WKWebView *> *gAddSpeedHackAdSessionParticipants = nil;
static const NSTimeInterval kAddSpeedHackAdSessionStaleSeconds = 40.0;
static NSTimeInterval gAddSpeedHackAdSessionStartTime = 0;
static BOOL gAddSpeedHackAdSessionNeedsProblemTail = NO;
static NSString *gAddSpeedHackAdSessionProblemTailReason = nil;
static const double kAddSpeedHackProblemTailSeconds = 20.0;
static const NSTimeInterval kAddSpeedHackSessionRemovalGraceSeconds = 6.0;
static NSTimeInterval gAddSpeedHackAdSessionEmptySinceTime = 0;

// v1.10.0: identity-aware short-gap reconnect. Fingerprints may evolve during one ad,
// so keep every observed fingerprint for the active session.
static NSMutableSet<NSString *> *gAddSpeedHackAdSessionFingerprints = nil;
static NSMutableSet<NSString *> *gAddSpeedHackAdSessionCreativeIDs = nil;
static NSString *gAddSpeedHackRecentEndedLogPath = nil;
static NSString *gAddSpeedHackRecentEndedSessionID = nil;
static NSSet<NSString *> *gAddSpeedHackRecentEndedFingerprints = nil;
static NSSet<NSString *> *gAddSpeedHackRecentEndedCreativeIDs = nil;
static NSTimeInterval gAddSpeedHackRecentEndedTime = 0;
static NSTimeInterval gAddSpeedHackRecentEndedStartTime = 0;
static const NSTimeInterval kAddSpeedHackFingerprintReconnectSeconds = 6.0;

static NSTimeInterval AddSpeedHackNow(void)
{
    return [NSDate timeIntervalSinceReferenceDate];
}

static void AddSpeedHackResetAdSessionState(void)
{
    NSString *oldPath = gAddSpeedHackAdSessionLogPath;
    for (WKWebView *webView in gAddSpeedHackAdSessionParticipants.allObjects) {
        objc_setAssociatedObject(webView, kAddSpeedHackWKLogPathKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKLogStartedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKWeakEvidenceKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKParticipantKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKLastFingerprintKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKLastAsyncDiagSeqKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if ([gAddSpeedHackActiveLogPath isEqualToString:oldPath]) gAddSpeedHackActiveLogPath = nil;
    gAddSpeedHackAdSessionID = nil;
    gAddSpeedHackAdSessionLogPath = nil;
    gAddSpeedHackAdSessionConfidence = nil;
    gAddSpeedHackAdSessionWeakSourceCount = 0;
    gAddSpeedHackAdSessionLastEvidenceTime = 0;
    gAddSpeedHackAdSessionStartTime = 0;
    gAddSpeedHackAdSessionNeedsProblemTail = NO;
    gAddSpeedHackAdSessionProblemTailReason = nil;
    gAddSpeedHackAdSessionEmptySinceTime = 0;
    gAddSpeedHackAdSessionParticipants = nil;
    gAddSpeedHackAdSessionFingerprints = nil;
    gAddSpeedHackAdSessionCreativeIDs = nil;
}


static NSMutableDictionary *AddSpeedHackWeakCandidateState(WKWebView *webView, BOOL createIfNeeded)
{
    if (!webView) return nil;
    NSMutableDictionary *state = objc_getAssociatedObject(webView, kAddSpeedHackWKCandidateStateKey);
    if (!state && createIfNeeded) {
        state = [@{
            @"first_seen_time": @(AddSpeedHackNow()),
            @"last_seen_time": @(AddSpeedHackNow()),
            @"probe_count": @0,
            @"max_visible_area_ratio": @0.0,
            @"max_visible_iframe_count": @0,
            @"max_same_origin_iframe_count": @0,
            @"max_cross_origin_iframe_count": @0,
            @"max_child_video_count": @0,
            @"max_child_canvas_count": @0
        } mutableCopy];
        objc_setAssociatedObject(webView, kAddSpeedHackWKCandidateStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static void AddSpeedHackObserveWeakIframeCandidate(WKWebView *webView, NSDictionary *snapshot)
{
    NSMutableDictionary *state = AddSpeedHackWeakCandidateState(webView, YES);
    if (!state) return;

    state[@"last_seen_time"] = @(AddSpeedHackNow());
    state[@"probe_count"] = @([state[@"probe_count"] unsignedIntegerValue] + 1);

    double visibleAreaRatio = [snapshot[@"iframe_max_visible_area_ratio"] doubleValue];
    if (visibleAreaRatio > [state[@"max_visible_area_ratio"] doubleValue]) state[@"max_visible_area_ratio"] = @(visibleAreaRatio);

    NSArray<NSString *> *keys = @[
        @"iframe_visible_count",
        @"iframe_same_origin_count",
        @"iframe_cross_origin_count",
        @"iframe_child_video_count",
        @"iframe_child_canvas_count"
    ];
    NSArray<NSString *> *stateKeys = @[
        @"max_visible_iframe_count",
        @"max_same_origin_iframe_count",
        @"max_cross_origin_iframe_count",
        @"max_child_video_count",
        @"max_child_canvas_count"
    ];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSInteger value = [snapshot[keys[i]] integerValue];
        if (value > [state[stateKeys[i]] integerValue]) state[stateKeys[i]] = @(value);
    }
}

static NSDictionary *AddSpeedHackWeakCandidatePromotionRecord(WKWebView *webView, NSString *promotionReason)
{
    NSMutableDictionary *state = AddSpeedHackWeakCandidateState(webView, NO);
    if (!state) return nil;

    NSTimeInterval firstSeen = [state[@"first_seen_time"] doubleValue];
    NSTimeInterval now = AddSpeedHackNow();
    NSDictionary *record = @{
        @"event": @"iframe_candidate_promoted",
        @"promotion_reason": promotionReason ?: @"strong_evidence",
        @"candidate_age_seconds": @(firstSeen > 0 ? MAX(0, now - firstSeen) : 0.0),
        @"candidate_probe_count": state[@"probe_count"] ?: @0,
        @"candidate_max_visible_area_ratio": state[@"max_visible_area_ratio"] ?: @0.0,
        @"candidate_max_visible_iframe_count": state[@"max_visible_iframe_count"] ?: @0,
        @"candidate_max_same_origin_iframe_count": state[@"max_same_origin_iframe_count"] ?: @0,
        @"candidate_max_cross_origin_iframe_count": state[@"max_cross_origin_iframe_count"] ?: @0,
        @"candidate_max_child_video_count": state[@"max_child_video_count"] ?: @0,
        @"candidate_max_child_canvas_count": state[@"max_child_canvas_count"] ?: @0
    };
    objc_setAssociatedObject(webView, kAddSpeedHackWKCandidateStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return record;
}
static void AddSpeedHackEndAdSession(NSString *reason)
{
    NSString *path = gAddSpeedHackAdSessionLogPath;
    if (path.length) {
        AddSpeedHackWriteLogToPath(@{
            @"event": @"ad_session_ended",
            @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
            @"confidence": gAddSpeedHackAdSessionConfidence ?: @"low",
            @"weak_source_count": @(gAddSpeedHackAdSessionWeakSourceCount),
            @"end_reason": reason ?: @"unknown",
            @"real_ad_elapsed_seconds": @(gAddSpeedHackAdSessionStartTime > 0 ? MAX(0, AddSpeedHackNow() - gAddSpeedHackAdSessionStartTime) : 0.0),
            @"problem_tail_active": @(gAddSpeedHackAdSessionNeedsProblemTail),
            @"problem_tail_seconds": @(gAddSpeedHackAdSessionNeedsProblemTail ? kAddSpeedHackProblemTailSeconds : 0.0),
            @"problem_tail_reason": gAddSpeedHackAdSessionProblemTailReason ?: @""
        }, path);
    }

    // Keep only the immediately preceding session as a reconnect candidate.
    if (path.length) {
        gAddSpeedHackRecentEndedLogPath = [path copy];
        gAddSpeedHackRecentEndedSessionID = [gAddSpeedHackAdSessionID copy];
        gAddSpeedHackRecentEndedFingerprints = [gAddSpeedHackAdSessionFingerprints copy] ?: [NSSet set];
        gAddSpeedHackRecentEndedCreativeIDs = [gAddSpeedHackAdSessionCreativeIDs copy] ?: [NSSet set];
        gAddSpeedHackRecentEndedTime = AddSpeedHackNow();
        gAddSpeedHackRecentEndedStartTime = gAddSpeedHackAdSessionStartTime;
    }
    AddSpeedHackResetAdSessionState();
}

static BOOL AddSpeedHackAdSessionIsStale(void)
{
    if (gAddSpeedHackAdSessionLogPath.length == 0 || gAddSpeedHackAdSessionLastEvidenceTime <= 0) return NO;
    return (AddSpeedHackNow() - gAddSpeedHackAdSessionLastEvidenceTime) > kAddSpeedHackAdSessionStaleSeconds;
}

static BOOL AddSpeedHackCreativeIDsCompatible(NSArray *creativeIDs)
{
    if (![creativeIDs isKindOfClass:[NSArray class]] || creativeIDs.count == 0 ||
        gAddSpeedHackRecentEndedCreativeIDs.count == 0) return YES;
    for (id item in creativeIDs) {
        if ([item isKindOfClass:[NSString class]] &&
            [gAddSpeedHackRecentEndedCreativeIDs containsObject:item]) return YES;
    }
    return NO;
}

static BOOL AddSpeedHackTryReconnectRecentEndedSession(NSString *fingerprint,
                                                        NSArray *creativeIDs,
                                                        NSString *reason)
{
    if (gAddSpeedHackAdSessionLogPath.length > 0) return NO;
    if (fingerprint.length == 0 || gAddSpeedHackRecentEndedLogPath.length == 0 ||
        gAddSpeedHackRecentEndedSessionID.length == 0 || gAddSpeedHackRecentEndedTime <= 0) return NO;

    NSTimeInterval now = AddSpeedHackNow();
    NSTimeInterval gap = now - gAddSpeedHackRecentEndedTime;
    if (gap < 0 || gap > kAddSpeedHackFingerprintReconnectSeconds) return NO;
    if (![gAddSpeedHackRecentEndedFingerprints containsObject:fingerprint]) return NO;
    if (!AddSpeedHackCreativeIDsCompatible(creativeIDs)) return NO;

    gAddSpeedHackAdSessionID = [gAddSpeedHackRecentEndedSessionID copy];
    gAddSpeedHackAdSessionLogPath = [gAddSpeedHackRecentEndedLogPath copy];
    gAddSpeedHackAdSessionConfidence = @"high";
    gAddSpeedHackAdSessionWeakSourceCount = 0;
    gAddSpeedHackAdSessionLastEvidenceTime = now;
    gAddSpeedHackAdSessionStartTime = gAddSpeedHackRecentEndedStartTime > 0 ? gAddSpeedHackRecentEndedStartTime : now;
    gAddSpeedHackAdSessionNeedsProblemTail = NO;
    gAddSpeedHackAdSessionProblemTailReason = nil;
    gAddSpeedHackAdSessionEmptySinceTime = 0;
    gAddSpeedHackAdSessionParticipants = [NSHashTable weakObjectsHashTable];
    gAddSpeedHackAdSessionFingerprints = [gAddSpeedHackRecentEndedFingerprints mutableCopy] ?: [NSMutableSet set];
    gAddSpeedHackAdSessionCreativeIDs = [gAddSpeedHackRecentEndedCreativeIDs mutableCopy] ?: [NSMutableSet set];
    gAddSpeedHackActiveLogPath = gAddSpeedHackAdSessionLogPath;

    AddSpeedHackWriteLogToPath(@{
        @"event": @"ad_session_reconnected_by_fingerprint",
        @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
        @"ad_fingerprint": fingerprint,
        @"gap_seconds": @(gap),
        @"reason": reason ?: @"new_evidence",
        @"creative_id_candidates": [creativeIDs isKindOfClass:[NSArray class]] ? creativeIDs : @[]
    }, gAddSpeedHackAdSessionLogPath);

    gAddSpeedHackRecentEndedLogPath = nil;
    gAddSpeedHackRecentEndedSessionID = nil;
    gAddSpeedHackRecentEndedFingerprints = nil;
    gAddSpeedHackRecentEndedCreativeIDs = nil;
    gAddSpeedHackRecentEndedTime = 0;
    gAddSpeedHackRecentEndedStartTime = 0;
    return YES;
}

static NSString *AddSpeedHackEnsureAdSession(WKWebView *webView,
                                               BOOL strongEvidence,
                                               BOOL weakEvidence,
                                               NSString *reason,
                                               NSString *fingerprint,
                                               NSArray *creativeIDs)
{
    if (!strongEvidence) return nil;

    if (AddSpeedHackAdSessionIsStale()) {
        NSTimeInterval now = AddSpeedHackNow();
        BOOL reconnectDuringRemovalGrace = (
            gAddSpeedHackAdSessionEmptySinceTime > 0 &&
            (now - gAddSpeedHackAdSessionEmptySinceTime) <= kAddSpeedHackSessionRemovalGraceSeconds
        );
        BOOL reconnectByActiveFingerprint = (
            fingerprint.length > 0 &&
            [gAddSpeedHackAdSessionFingerprints containsObject:fingerprint]
        );
        if (reconnectDuringRemovalGrace && gAddSpeedHackAdSessionLogPath.length) {
            AddSpeedHackWriteLogToPath(@{
                @"event": @"ad_session_reconnected_during_removal_grace",
                @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                @"stale_gap_seconds": @(gAddSpeedHackAdSessionLastEvidenceTime > 0 ? MAX(0, now - gAddSpeedHackAdSessionLastEvidenceTime) : 0.0),
                @"empty_gap_seconds": @(MAX(0, now - gAddSpeedHackAdSessionEmptySinceTime)),
                @"reason": reason ?: @"new_evidence"
            }, gAddSpeedHackAdSessionLogPath);
        } else if (reconnectByActiveFingerprint && gAddSpeedHackAdSessionLogPath.length) {
            AddSpeedHackWriteLogToPath(@{
                @"event": @"ad_session_reconnected_by_fingerprint",
                @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                @"ad_fingerprint": fingerprint,
                @"stale_gap_seconds": @(gAddSpeedHackAdSessionLastEvidenceTime > 0 ? MAX(0, now - gAddSpeedHackAdSessionLastEvidenceTime) : 0.0),
                @"reason": reason ?: @"new_evidence",
                @"creative_id_candidates": [creativeIDs isKindOfClass:[NSArray class]] ? creativeIDs : @[]
            }, gAddSpeedHackAdSessionLogPath);
        } else {
            AddSpeedHackEndAdSession(@"stale_before_new_evidence");
            AddSpeedHackTryReconnectRecentEndedSession(fingerprint, creativeIDs, reason);
        }
    }

    BOOL created = NO;
    if (gAddSpeedHackAdSessionLogPath.length == 0) {
        __block NSString *newPath = nil;
        dispatch_sync(AddSpeedHackLogQueue(), ^{ newPath = AddSpeedHackNewLogPath(); });
        if (newPath.length == 0) return nil;

        gAddSpeedHackAdSessionID = NSUUID.UUID.UUIDString;
        gAddSpeedHackAdSessionLogPath = newPath;
        gAddSpeedHackAdSessionConfidence = strongEvidence ? @"high" : @"low";
        gAddSpeedHackAdSessionWeakSourceCount = 0;
        gAddSpeedHackAdSessionStartTime = AddSpeedHackNow();
        gAddSpeedHackAdSessionNeedsProblemTail = NO;
        gAddSpeedHackAdSessionProblemTailReason = nil;
        gAddSpeedHackAdSessionParticipants = [NSHashTable weakObjectsHashTable];
        gAddSpeedHackAdSessionFingerprints = [NSMutableSet set];
        gAddSpeedHackAdSessionCreativeIDs = [NSMutableSet set];
        created = YES;
        gAddSpeedHackActiveLogPath = newPath;
    }

    if (!gAddSpeedHackAdSessionParticipants) gAddSpeedHackAdSessionParticipants = [NSHashTable weakObjectsHashTable];
    if (webView) {
        [gAddSpeedHackAdSessionParticipants addObject:webView];
        gAddSpeedHackAdSessionEmptySinceTime = 0;
        objc_setAssociatedObject(webView, kAddSpeedHackWKParticipantKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKLogPathKey, gAddSpeedHackAdSessionLogPath, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(webView, kAddSpeedHackWKLogStartedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        if (weakEvidence && ![objc_getAssociatedObject(webView, kAddSpeedHackWKWeakEvidenceKey) boolValue]) {
            objc_setAssociatedObject(webView, kAddSpeedHackWKWeakEvidenceKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            gAddSpeedHackAdSessionWeakSourceCount++;
        }
    }

    NSString *oldConfidence = gAddSpeedHackAdSessionConfidence ?: @"low";
    if (strongEvidence) {
        gAddSpeedHackAdSessionConfidence = @"high";
    } else if (gAddSpeedHackAdSessionWeakSourceCount >= 2 && ![oldConfidence isEqualToString:@"high"]) {
        gAddSpeedHackAdSessionConfidence = @"medium";
    }
    gAddSpeedHackAdSessionLastEvidenceTime = AddSpeedHackNow();

    if (created) {
        AddSpeedHackWriteLogToPath(@{
            @"event": @"ad_session_started",
            @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
            @"confidence": gAddSpeedHackAdSessionConfidence ?: @"low",
            @"start_reason": reason ?: @"unknown",
            @"state": strongEvidence ? @"confirmed" : @"pending",
            @"legacy_minimum_ad_elapsed_seconds": @0,
            @"real_ad_elapsed_seconds": @0
        }, gAddSpeedHackAdSessionLogPath);
    } else if (![oldConfidence isEqualToString:gAddSpeedHackAdSessionConfidence]) {
        AddSpeedHackWriteLogToPath(@{
            @"event": @"ad_session_confidence_changed",
            @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
            @"from": oldConfidence,
            @"to": gAddSpeedHackAdSessionConfidence ?: @"low",
            @"reason": reason ?: @"additional_evidence",
            @"weak_source_count": @(gAddSpeedHackAdSessionWeakSourceCount)
        }, gAddSpeedHackAdSessionLogPath);
    }

    return gAddSpeedHackAdSessionLogPath;
}

static NSString *AddSpeedHackLogPathForWebView(WKWebView *webView, BOOL createIfNeeded)
{
    if (!webView) return nil;
    NSString *path = objc_getAssociatedObject(webView, kAddSpeedHackWKLogPathKey);
    if (path.length || !createIfNeeded) return path;
    return gAddSpeedHackAdSessionLogPath;
}

static NSString *AddSpeedHackKnownProblemFamilyFromRecord(NSDictionary *record)
{
    NSArray *parts = [record[@"fingerprint_video_parts"] isKindOfClass:[NSArray class]] ? record[@"fingerprint_video_parts"] : @[];
    for (id item in parts) {
        NSString *part = [item isKindOfClass:[NSString class]] ? [item lowercaseString] : @"";
        if ([part containsString:@"file://oe8f937c_"]) return @"gossip_harbor_family";
        if ([part containsString:@"file://o9147b6a_"]) return @"voidpet_family";
        if ([part containsString:@"file://o6b5ee74_"]) return @"meje_kyodan_family";
    }
    return nil;
}

// v1.11.0 diagnostic-only: extended probes keep observing after the initial schedule
// (which ends at 25 s) so the end of the ad and post-release state reach the log.
// They only run the diagnostic script; they never inject or re-run the acceleration script.
static const NSTimeInterval kAddSpeedHackExtendedProbeStart = 30.0;
static const NSTimeInterval kAddSpeedHackExtendedProbeInterval = 5.0;
static const NSTimeInterval kAddSpeedHackExtendedProbeMax = 180.0;
static const NSUInteger kAddSpeedHackExtendedProbeHiddenLimit = 2;

static BOOL AddSpeedHackViewEffectivelyVisible(UIView *view)
{
    if (!view || !view.window) return NO;
    for (UIView *v = view; v; v = v.superview) {
        if (v.hidden || v.alpha < 0.01) return NO;
    }
    return YES;
}

// v1.14.0 diagnostic-only: snapshot of the native view tree around the ad (class, frame, text),
// to find UI that JavaScript cannot see, such as a native countdown or close button.
// The inside of every WKWebView is skipped. Hidden subtrees are listed but not descended.
static void AddSpeedHackCollectNativeViews(UIView *view, NSUInteger depth, NSMutableArray *out, NSUInteger limit)
{
    if (!view || out.count >= limit || depth > 40) return;
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"d"] = @(depth);
    entry[@"cls"] = NSStringFromClass([view class]) ?: @"";
    CGRect f = [view convertRect:view.bounds toView:nil];
    entry[@"frame"] = [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f", f.origin.x, f.origin.y, f.size.width, f.size.height];
    if (view.hidden) entry[@"hidden"] = @YES;
    if (view.alpha < 0.999) entry[@"alpha"] = @(round(view.alpha * 100) / 100.0);
    NSString *text = nil;
    if ([view isKindOfClass:[UILabel class]]) text = ((UILabel *)view).text;
    else if ([view isKindOfClass:[UIButton class]]) text = [((UIButton *)view) currentTitle];
    if (text.length == 0) text = view.accessibilityLabel;
    if (text.length > 0) entry[@"text"] = text.length > 60 ? [text substringToIndex:60] : text;
    if (view.userInteractionEnabled && ([view isKindOfClass:[UIControl class]] || view.gestureRecognizers.count > 0)) entry[@"tappable"] = @YES;
    [out addObject:entry];
    if (view.hidden || [view isKindOfClass:[WKWebView class]]) return;
    for (UIView *sub in view.subviews) {
        if (out.count >= limit) break;
        AddSpeedHackCollectNativeViews(sub, depth + 1, out, limit);
    }
}

static BOOL AddSpeedHackShouldSnapshotNativeViews(NSTimeInterval delay)
{
    static const NSTimeInterval kSnapshotDelays[] = {3.0, 12.0, 25.0};
    for (size_t i = 0; i < sizeof(kSnapshotDelays) / sizeof(kSnapshotDelays[0]); i++) {
        if (fabs(delay - kSnapshotDelays[i]) < 0.001) return YES;
    }
    // Extended probes: every 10 s.
    return (delay > 25.001 && fabs(fmod(delay, 10.0)) < 0.001);
}

static void AddSpeedHackProbeWKWebView(WKWebView *webView, NSTimeInterval delay, NSString *sessionID)
{
    if (!webView) return;

    [webView evaluateJavaScript:AdSpeedDiagnosticScript()
              completionHandler:^(id result, NSError *error) {
        NSMutableDictionary *record = [NSMutableDictionary dictionary];
        record[@"event"] = @"wk_probe";
        record[@"probe_delay_seconds"] = @(delay);
        record[@"probe_phase"] = (delay > kProbeDelays[kProbeDelayCount - 1] + 0.001) ? @"extended" : @"initial";
        record[@"native_window_attached"] = @(webView.window != nil);
        record[@"native_effectively_visible"] = @(AddSpeedHackViewEffectivelyVisible(webView));
        record[@"session_id"] = sessionID ?: @"";

        NSString *currentSessionID = objc_getAssociatedObject(webView, kAddSpeedHackWKSessionKey);
        BOOL isCurrentSession = (sessionID.length > 0 && [currentSessionID isEqualToString:sessionID]);
        // v1.12.0: one navigation often schedules injection 2-3 times in a row. Only the newest
        // navigation session writes probes, so each probe time appears once in the log.
        if (!isCurrentSession) return;
        record[@"current_navigation_session"] = @(isCurrentSession);

        NSString *nativeURL = webView.URL.absoluteString;
        if (nativeURL.length > 0) record[@"native_page_url"] = nativeURL;

        BOOL knownSurface = NO;
        if ([result isKindOfClass:[NSDictionary class]]) {
            NSDictionary *snapshot = (NSDictionary *)result;
            [record addEntriesFromDictionary:snapshot];

            NSDictionary *identity = AddSpeedHackIdentityFromSnapshot(snapshot, nativeURL ?: @"");
            [record addEntriesFromDictionary:identity];

            NSString *problemFamily = AddSpeedHackKnownProblemFamilyFromRecord(record);
            if (problemFamily.length) {
                gAddSpeedHackAdSessionProblemTailReason = problemFamily;
            }
            /* v1.8.0 diagnostic-only: do not alter playback for known problem families. */
            record[@"real_ad_elapsed_seconds"] = @(gAddSpeedHackAdSessionStartTime > 0 ? MAX(0, AddSpeedHackNow() - gAddSpeedHackAdSessionStartTime) : 0.0);
            record[@"problem_tail_active"] = @(gAddSpeedHackAdSessionNeedsProblemTail);
            record[@"problem_tail_seconds"] = @(gAddSpeedHackAdSessionNeedsProblemTail ? kAddSpeedHackProblemTailSeconds : 0.0);
            record[@"problem_tail_reason"] = @"";
            record[@"known_problem_family"] = gAddSpeedHackAdSessionProblemTailReason ?: @"";
            record[@"minimum_real_time_rule_seconds"] = @25.0;
            record[@"minimum_real_time_rule_family"] = [snapshot[@"minimum_real_time_family"] isKindOfClass:[NSString class]] ? snapshot[@"minimum_real_time_family"] : @"";
            record[@"minimum_real_time_safe_to_close"] = @([snapshot[@"minimum_real_time_safe_to_close"] boolValue]);

            NSArray *asyncEvents = [snapshot[@"async_diag_events"] isKindOfClass:[NSArray class]] ? snapshot[@"async_diag_events"] : @[];
            NSInteger lastAsyncSeq = [objc_getAssociatedObject(webView, kAddSpeedHackWKLastAsyncDiagSeqKey) integerValue];
            NSMutableArray *newAsyncEvents = [NSMutableArray array];
            NSInteger newestAsyncSeq = lastAsyncSeq;
            for (id item in asyncEvents) {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                NSInteger seq = [item[@"seq"] integerValue];
                if (seq > lastAsyncSeq) [newAsyncEvents addObject:item];
                if (seq > newestAsyncSeq) newestAsyncSeq = seq;
            }
            if (newestAsyncSeq > lastAsyncSeq) objc_setAssociatedObject(webView, kAddSpeedHackWKLastAsyncDiagSeqKey, @(newestAsyncSeq), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (newAsyncEvents.count > 0) {
                record[@"async_events_new"] = newAsyncEvents;
                record[@"async_events_new_count"] = @(newAsyncEvents.count);
            }

            NSInteger videoCount = [snapshot[@"video_count"] integerValue];
            NSInteger canvasCount = [snapshot[@"canvas_count"] integerValue];
            NSInteger iframeCount = [snapshot[@"iframe_count"] integerValue];
            BOOL runtimeInstalled = [snapshot[@"runtime_installed"] boolValue];
            BOOL canvasPokeApplied = [snapshot[@"canvas_poke_applied"] boolValue];

            record[@"html5_video_detected"] = @(videoCount > 0);
            record[@"html5_acceleration_applied"] = @(videoCount > 0 && runtimeInstalled);
            record[@"canvas_playable_detected"] = @(canvasCount > 0);
            record[@"canvas_processing_applied"] = @(canvasPokeApplied);
            record[@"iframe_detected"] = @(iframeCount > 0);

            knownSurface = (videoCount > 0 || canvasCount > 0);
            record[@"handled_html_surface_detected_this_probe"] = @(knownSurface);
            record[@"iframe_only_candidate"] = @(iframeCount > 0 && videoCount == 0 && canvasCount == 0);

            if (videoCount == 0 && canvasCount == 0) {
                NSInteger crossOriginCount = [snapshot[@"iframe_cross_origin_count"] integerValue];
                NSInteger childVideoCount = [snapshot[@"iframe_child_video_count"] integerValue];
                if (childVideoCount > 0) {
                    record[@"unaccelerated_surface_reason"] = @"video_inside_same_origin_iframe_not_top_document";
                } else if (iframeCount > 0 && crossOriginCount > 0) {
                    record[@"unaccelerated_surface_reason"] = @"cross_origin_iframe_only_or_media_hidden_inside_iframe";
                } else if (iframeCount > 0) {
                    record[@"unaccelerated_surface_reason"] = @"iframe_only_no_top_level_video_or_canvas";
                } else {
                    record[@"unaccelerated_surface_reason"] = @"no_top_level_video_canvas_or_iframe_detected";
                }
            }

            if (knownSurface && isCurrentSession) {
                objc_setAssociatedObject(webView,
                                         kAddSpeedHackWKHandledSurfaceKey,
                                         @YES,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        } else if (error) {
            record[@"diagnostic_error"] = error.localizedDescription ?: @"unknown";
        }

        record[@"known_surface_detected_this_probe"] = @(knownSurface);

        BOOL iframeOnlyCandidate = [record[@"iframe_only_candidate"] boolValue];
        NSInteger iframeChildVideoCount = [record[@"iframe_child_video_count"] integerValue];
        NSInteger iframeChildCanvasCount = [record[@"iframe_child_canvas_count"] integerValue];
        BOOL sameOriginIframeMedia = (iframeChildVideoCount > 0 || iframeChildCanvasCount > 0);
        BOOL strongEvidence = (knownSurface || sameOriginIframeMedia);
        BOOL weakEvidence = (iframeOnlyCandidate && !strongEvidence);
        NSString *reason = knownSurface ? @"handled_html_surface" : (sameOriginIframeMedia ? @"same_origin_iframe_media" : (weakEvidence ? @"iframe_only_candidate" : @"none"));

        if (weakEvidence && [result isKindOfClass:[NSDictionary class]]) {
            AddSpeedHackObserveWeakIframeCandidate(webView, (NSDictionary *)result);
            NSMutableDictionary *candidateState = AddSpeedHackWeakCandidateState(webView, NO);
            if (candidateState) {
                record[@"iframe_candidate_state"] = @"pending";
                record[@"iframe_candidate_probe_count"] = candidateState[@"probe_count"] ?: @0;
                record[@"iframe_candidate_age_seconds"] = @([candidateState[@"first_seen_time"] doubleValue] > 0 ? MAX(0, AddSpeedHackNow() - [candidateState[@"first_seen_time"] doubleValue]) : 0.0);
            }
        }

        NSDictionary *promotionRecord = strongEvidence ? AddSpeedHackWeakCandidatePromotionRecord(webView, reason) : nil;
        NSString *logPath = AddSpeedHackLogPathForWebView(webView, NO);
        NSString *currentFingerprint = [record[@"ad_fingerprint"] isKindOfClass:[NSString class]] ? record[@"ad_fingerprint"] : @"";
        NSArray *currentCreativeIDs = [record[@"creative_id_candidates"] isKindOfClass:[NSArray class]] ? record[@"creative_id_candidates"] : @[];
        if (strongEvidence) {
            AddSpeedHackTryReconnectRecentEndedSession(currentFingerprint, currentCreativeIDs, reason);
            logPath = AddSpeedHackEnsureAdSession(webView, YES, NO, reason, currentFingerprint, currentCreativeIDs);
            if (currentFingerprint.length) {
                if (!gAddSpeedHackAdSessionFingerprints) gAddSpeedHackAdSessionFingerprints = [NSMutableSet set];
                [gAddSpeedHackAdSessionFingerprints addObject:currentFingerprint];
            }
            if (!gAddSpeedHackAdSessionCreativeIDs) gAddSpeedHackAdSessionCreativeIDs = [NSMutableSet set];
            for (id creativeID in currentCreativeIDs) {
                if ([creativeID isKindOfClass:[NSString class]] && [creativeID length] > 0) {
                    [gAddSpeedHackAdSessionCreativeIDs addObject:creativeID];
                }
            }
        }
        BOOL logStarted = (logPath.length > 0);
        if (logStarted) {
            if (promotionRecord) {
                NSMutableDictionary *promotion = [promotionRecord mutableCopy];
                promotion[@"ad_session_id"] = gAddSpeedHackAdSessionID ?: @"";
                AddSpeedHackWriteLogToPath(promotion, logPath);
            }
            record[@"ad_session_id"] = gAddSpeedHackAdSessionID ?: @"";
            record[@"ad_session_confidence"] = gAddSpeedHackAdSessionConfidence ?: @"low";
            record[@"ad_evidence_strength"] = strongEvidence ? @"strong" : (weakEvidence ? @"weak" : @"none");

            NSString *fingerprint = [record[@"ad_fingerprint"] isKindOfClass:[NSString class]] ? record[@"ad_fingerprint"] : @"";
            if (fingerprint.length) {
                if (!gAddSpeedHackAdSessionFingerprints) gAddSpeedHackAdSessionFingerprints = [NSMutableSet set];
                [gAddSpeedHackAdSessionFingerprints addObject:fingerprint];
            }
            NSArray *observedCreativeIDs = [record[@"creative_id_candidates"] isKindOfClass:[NSArray class]] ? record[@"creative_id_candidates"] : @[];
            if (!gAddSpeedHackAdSessionCreativeIDs) gAddSpeedHackAdSessionCreativeIDs = [NSMutableSet set];
            for (id creativeID in observedCreativeIDs) {
                if ([creativeID isKindOfClass:[NSString class]] && [creativeID length] > 0) {
                    [gAddSpeedHackAdSessionCreativeIDs addObject:creativeID];
                }
            }
            NSString *previousFingerprint = objc_getAssociatedObject(webView, kAddSpeedHackWKLastFingerprintKey);
            if (fingerprint.length && ![fingerprint isEqualToString:previousFingerprint]) {
                objc_setAssociatedObject(webView, kAddSpeedHackWKLastFingerprintKey, fingerprint, OBJC_ASSOCIATION_COPY_NONATOMIC);
                AddSpeedHackWriteLogToPath(@{
                    @"event": @"ad_identity_observed",
                    @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                    @"ad_fingerprint": fingerprint,
                    @"optimization_profile_key": record[@"optimization_profile_key"] ?: @"",
                    @"ad_network_candidate": record[@"ad_network_candidate"] ?: @"unknown",
                    @"fingerprint_quality": record[@"fingerprint_quality"] ?: @"low",
                    @"creative_id_candidates": record[@"creative_id_candidates"] ?: @[],
                    @"fingerprint_page": record[@"fingerprint_page"] ?: @"",
                    @"fingerprint_video_parts": record[@"fingerprint_video_parts"] ?: @[],
                    @"fingerprint_iframe_parts": record[@"fingerprint_iframe_parts"] ?: @[]
                }, logPath);
            }
            AddSpeedHackWriteLogToPath(record, logPath);
            if (AddSpeedHackShouldSnapshotNativeViews(delay) && webView.window) {
                NSMutableArray *views = [NSMutableArray array];
                AddSpeedHackCollectNativeViews(webView.window, 0, views, 250);
                AddSpeedHackWriteLogToPath(@{
                    @"event": @"native_view_snapshot",
                    @"session_id": sessionID ?: @"",
                    @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                    @"probe_delay_seconds": @(delay),
                    @"native_page_url": webView.URL.absoluteString ?: @"",
                    @"view_count": @(views.count),
                    @"views": views
                }, logPath);
            }
        }

        if (fabs(delay - kProbeDelays[kProbeDelayCount - 1]) < 0.001 && isCurrentSession && logStarted) {
            BOOL everSawHandledSurface = [objc_getAssociatedObject(webView, kAddSpeedHackWKHandledSurfaceKey) boolValue];
            AddSpeedHackWriteLogToPath(@{
                @"event": @"wk_coverage_summary",
                @"session_id": sessionID ?: @"",
                @"native_page_url": nativeURL ?: @"",
                @"handled_html_surface_seen": @(everSawHandledSurface),
                @"no_handled_html_surface_observed": @(!everSawHandledSurface),
                @"note": @"Observation only. This is not a reward-success or reward-failure judgment."
            }, logPath);
        }
    }];
}

static void InjectIntoWKWebView(WKWebView *webView, NSTimeInterval delay, NSString *sessionID)
{
    if (!webView) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [webView evaluateJavaScript:AdSpeedHTML5Script()
                  completionHandler:^(__unused id result, __unused NSError *error) {
            AddSpeedHackProbeWKWebView(webView, delay, sessionID);
        }];
    });
}

// v1.13.0: some SDKs (Moloco) hide their WebView after the ad instead of removing it, so the
// session stayed open and the next ad was written into the same file. End the session when every
// participating WebView is hidden or detached.
static BOOL AddSpeedHackSessionHasVisibleParticipant(void)
{
    for (WKWebView *other in gAddSpeedHackAdSessionParticipants.allObjects) {
        if (AddSpeedHackViewEffectivelyVisible(other)) return YES;
    }
    return NO;
}

static void AddSpeedHackEndSessionIfParticipantsHidden(WKWebView *webView, NSString *logPath)
{
    if (!webView || logPath.length == 0) return;
    if (![gAddSpeedHackAdSessionLogPath isEqualToString:logPath]) return;
    if (![gAddSpeedHackAdSessionParticipants containsObject:webView]) return;
    for (WKWebView *other in gAddSpeedHackAdSessionParticipants.allObjects) {
        if (AddSpeedHackViewEffectivelyVisible(other)) return;
    }
    AddSpeedHackEndAdSession(@"participant_webviews_hidden");
}

static void AddSpeedHackScheduleExtendedProbe(WKWebView *webView, NSTimeInterval delay, NSString *sessionID, NSUInteger hiddenStreak)
{
    if (!webView || delay > kAddSpeedHackExtendedProbeMax + 0.001) return;
    __weak WKWebView *weakWebView = webView;
    NSTimeInterval wait = (delay <= kAddSpeedHackExtendedProbeStart + 0.001)
        ? (kAddSpeedHackExtendedProbeStart - kProbeDelays[kProbeDelayCount - 1])
        : kAddSpeedHackExtendedProbeInterval;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WKWebView *strongWebView = weakWebView;
        if (!strongWebView) return;
        NSString *currentSessionID = objc_getAssociatedObject(strongWebView, kAddSpeedHackWKSessionKey);
        if (![currentSessionID isEqualToString:sessionID]) return; // a newer navigation owns this WebView
        NSString *logPath = AddSpeedHackLogPathForWebView(strongWebView, NO);

        BOOL visible = AddSpeedHackViewEffectivelyVisible(strongWebView);
        NSUInteger streak = visible ? 0 : hiddenStreak + 1;
        if (streak >= kAddSpeedHackExtendedProbeHiddenLimit) {
            if (logPath.length) {
                AddSpeedHackWriteLogToPath(@{
                    @"event": @"wk_extended_probe_stopped",
                    @"session_id": sessionID ?: @"",
                    @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                    @"stop_reason": strongWebView.window ? @"webview_hidden" : @"webview_detached_from_window",
                    @"probe_delay_seconds": @(delay)
                }, logPath);
            }
            AddSpeedHackEndSessionIfParticipantsHidden(strongWebView, logPath);
            return;
        }
        if (visible) AddSpeedHackProbeWKWebView(strongWebView, delay, sessionID);

        NSTimeInterval next = delay + kAddSpeedHackExtendedProbeInterval;
        if (next > kAddSpeedHackExtendedProbeMax + 0.001) {
            if (logPath.length) {
                AddSpeedHackWriteLogToPath(@{
                    @"event": @"wk_extended_probe_stopped",
                    @"session_id": sessionID ?: @"",
                    @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                    @"stop_reason": @"max_duration_reached",
                    @"probe_delay_seconds": @(delay)
                }, logPath);
            }
            return;
        }
        AddSpeedHackScheduleExtendedProbe(strongWebView, next, sessionID, streak);
    });
}

static void ScheduleWKWebViewInjection(WKWebView *webView, BOOL beginNewAd, NSString *rootURL, NSString *loadKind)
{
    if (!webView) return;
    __weak WKWebView *weakWebView = webView;

    NSString *sessionID = NSUUID.UUID.UUIDString;
    objc_setAssociatedObject(webView,
                             kAddSpeedHackWKSessionKey,
                             sessionID,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(webView,
                             kAddSpeedHackWKHandledSurfaceKey,
                             @NO,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(webView,
                             kAddSpeedHackWKCandidateStateKey,
                             nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSMutableDictionary *navigationRecord = [@{
        @"event": @"wk_navigation_scheduled",
        @"session_id": sessionID,
        @"native_page_url": webView.URL.absoluteString ?: @"",
        @"load_kind": loadKind ?: @"unknown",
        @"root_boundary_candidate": @NO
    } mutableCopy];
    if (rootURL.length) navigationRecord[@"root_candidate_url"] = rootURL;
    NSString *logPath = AddSpeedHackLogPathForWebView(webView, NO);
    if (logPath.length) AddSpeedHackWriteLogToPath(navigationRecord, logPath);

    for (NSUInteger i = 0; i < kProbeDelayCount; i++) {
        NSTimeInterval delay = kProbeDelays[i];
        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW,
                          (int64_t)(delay * NSEC_PER_SEC)),
            dispatch_get_main_queue(),
            ^{
                WKWebView *strongWebView = weakWebView;
                if (strongWebView) InjectIntoWKWebView(strongWebView, delay, sessionID);
                if (strongWebView && i == kProbeDelayCount - 1) {
                    AddSpeedHackScheduleExtendedProbe(strongWebView, kAddSpeedHackExtendedProbeStart, sessionID, 0);
                }
            }
        );
    }
}

static void SwizzleInstanceMethod(Class cls, SEL originalSEL, SEL replacementSEL)
{
    Method originalMethod = class_getInstanceMethod(cls, originalSEL);
    Method replacementMethod = class_getInstanceMethod(cls, replacementSEL);
    if (!originalMethod || !replacementMethod) return;

    BOOL added = class_addMethod(
        cls,
        originalSEL,
        method_getImplementation(replacementMethod),
        method_getTypeEncoding(replacementMethod)
    );

    if (added) {
        class_replaceMethod(
            cls,
            replacementSEL,
            method_getImplementation(originalMethod),
            method_getTypeEncoding(originalMethod)
        );
    } else {
        method_exchangeImplementations(originalMethod, replacementMethod);
    }
}

@interface AVPlayer (AdSpeedHackRuntime)
- (void)adspeed_setRate:(float)rate;
- (float)adspeed_rate;
@end

@implementation AVPlayer (AdSpeedHackRuntime)

- (void)adspeed_setRate:(float)rate
{
    // v1.12.0: log once per AVPlayerItem instead of once per AVPlayer, because SDKs reuse the
    // same player for later ads (those ads were accelerated but left no log in v1.11.0).
    AVPlayerItem *item = self.currentItem;
    NSValue *itemKey = item ? [NSValue valueWithNonretainedObject:item] : [NSValue valueWithNonretainedObject:self];
    NSValue *loggedKey = objc_getAssociatedObject(self, kAddSpeedHackAVLoggedKey);
    if (rate != 0.0f && ![loggedKey isEqual:itemKey]) {
        BOOL reusedPlayer = (loggedKey != nil);
        objc_setAssociatedObject(self,
                                 kAddSpeedHackAVLoggedKey,
                                 itemKey,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSString *itemURL = @"";
        if ([item.asset isKindOfClass:[AVURLAsset class]]) {
            NSURL *u = ((AVURLAsset *)item.asset).URL;
            itemURL = u.isFileURL ? (u.lastPathComponent ?: @"") : (u.absoluteString ?: @"");
            if (itemURL.length > 240) itemURL = [itemURL substringToIndex:240];
        }
        NSString *logPath = AddSpeedHackEnsureAdSession(nil, YES, NO, @"avplayer_activity", nil, nil);
        if (logPath.length) {
            AddSpeedHackWriteLogToPath(@{
                @"event": @"avplayer_acceleration_applied",
                @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
                @"ad_session_confidence": gAddSpeedHackAdSessionConfidence ?: @"high",
                @"requested_rate": @(rate),
                @"multiplier": @(kAVPlayerMultiplier),
                @"applied_rate": @(rate * kAVPlayerMultiplier),
                @"avplayer_reused": @(reusedPlayer),
                @"item_url": itemURL ?: @"",
                @"item_duration_seconds": item ? @(CMTimeGetSeconds(item.duration)) : @(-1)
            }, logPath);
        }
    }

    [self adspeed_setRate:(rate * kAVPlayerMultiplier)];
}

- (float)adspeed_rate
{
    float originalRate = [self adspeed_rate];
    return originalRate * 0.5f;
}
@end

@interface WKWebView (AdSpeedHackRuntime)
- (WKNavigation *)adspeed_loadRequest:(NSURLRequest *)request;
- (WKNavigation *)adspeed_loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL;
- (WKNavigation *)adspeed_loadData:(NSData *)data MIMEType:(NSString *)MIMEType characterEncodingName:(NSString *)characterEncodingName baseURL:(NSURL *)baseURL;
- (WKNavigation *)adspeed_loadFileURL:(NSURL *)URL allowingReadAccessToURL:(NSURL *)readAccessURL;
- (WKNavigation *)adspeed_reload;
- (WKNavigation *)adspeed_reloadFromOrigin;
- (void)adspeed_removeFromSuperview;
- (void)adspeed_didMoveToWindow;
@end

@implementation WKWebView (AdSpeedHackRuntime)

- (WKNavigation *)adspeed_loadRequest:(NSURLRequest *)request
{
    WKNavigation *navigation = [self adspeed_loadRequest:request];
    ScheduleWKWebViewInjection(self, YES, request.URL.absoluteString, @"loadRequest");
    return navigation;
}

- (WKNavigation *)adspeed_loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL
{
    WKNavigation *navigation = [self adspeed_loadHTMLString:string baseURL:baseURL];
    ScheduleWKWebViewInjection(self, YES, baseURL.absoluteString, @"loadHTMLString");
    return navigation;
}

- (WKNavigation *)adspeed_loadData:(NSData *)data MIMEType:(NSString *)MIMEType characterEncodingName:(NSString *)characterEncodingName baseURL:(NSURL *)baseURL
{
    WKNavigation *navigation = [self adspeed_loadData:data MIMEType:MIMEType characterEncodingName:characterEncodingName baseURL:baseURL];
    ScheduleWKWebViewInjection(self, YES, baseURL.absoluteString, @"loadData");
    return navigation;
}

- (WKNavigation *)adspeed_loadFileURL:(NSURL *)URL allowingReadAccessToURL:(NSURL *)readAccessURL
{
    WKNavigation *navigation = [self adspeed_loadFileURL:URL allowingReadAccessToURL:readAccessURL];
    ScheduleWKWebViewInjection(self, YES, URL.absoluteString, @"loadFileURL");
    return navigation;
}

- (WKNavigation *)adspeed_reload
{
    WKNavigation *navigation = [self adspeed_reload];
    ScheduleWKWebViewInjection(self, NO, self.URL.absoluteString, @"reload");
    return navigation;
}

- (WKNavigation *)adspeed_reloadFromOrigin
{
    WKNavigation *navigation = [self adspeed_reloadFromOrigin];
    ScheduleWKWebViewInjection(self, NO, self.URL.absoluteString, @"reloadFromOrigin");
    return navigation;
}

// v1.14.0: a session also ends when the remaining participants are all hidden (Moloco keeps its
// hidden WebView as a participant, which kept the session open across several ads).
static void AddSpeedHackScheduleEndIfNoVisibleParticipants(NSString *path, NSString *reason)
{
    if (path.length == 0 || ![path isEqualToString:gAddSpeedHackAdSessionLogPath]) return;
    if (AddSpeedHackSessionHasVisibleParticipant()) return;
    if (gAddSpeedHackAdSessionEmptySinceTime > 0) return; // already waiting
    NSTimeInterval emptySince = AddSpeedHackNow();
    gAddSpeedHackAdSessionEmptySinceTime = emptySince;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kAddSpeedHackSessionRemovalGraceSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BOOL sameEmptyGeneration = (gAddSpeedHackAdSessionEmptySinceTime > 0 && fabs(gAddSpeedHackAdSessionEmptySinceTime - emptySince) < 0.001);
        if (!sameEmptyGeneration || ![path isEqualToString:gAddSpeedHackAdSessionLogPath]) return;
        if (AddSpeedHackSessionHasVisibleParticipant()) { gAddSpeedHackAdSessionEmptySinceTime = 0; return; }
        AddSpeedHackEndAdSession(gAddSpeedHackAdSessionParticipants.allObjects.count == 0 ? @"last_participating_webview_removed" : reason);
    });
}

- (void)adspeed_removeFromSuperview
{
    BOOL wasParticipant = [objc_getAssociatedObject(self, kAddSpeedHackWKParticipantKey) boolValue];
    NSString *path = objc_getAssociatedObject(self, kAddSpeedHackWKLogPathKey);
    [self adspeed_removeFromSuperview];

    if (wasParticipant && path.length && [path isEqualToString:gAddSpeedHackAdSessionLogPath]) {
        [gAddSpeedHackAdSessionParticipants removeObject:self];
        AddSpeedHackWriteLogToPath(@{
            @"event": @"ad_webview_removed",
            @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
            @"native_page_url": self.URL.absoluteString ?: @""
        }, path);
        AddSpeedHackScheduleEndIfNoVisibleParticipants(path, @"remaining_participants_hidden");
    }
}

- (void)adspeed_didMoveToWindow
{
    [self adspeed_didMoveToWindow];
    BOOL wasParticipant = [objc_getAssociatedObject(self, kAddSpeedHackWKParticipantKey) boolValue];
    NSString *path = objc_getAssociatedObject(self, kAddSpeedHackWKLogPathKey);
    if (wasParticipant && self.window == nil && path.length && [path isEqualToString:gAddSpeedHackAdSessionLogPath]) {
        AddSpeedHackWriteLogToPath(@{
            @"event": @"ad_webview_detached_from_window",
            @"ad_session_id": gAddSpeedHackAdSessionID ?: @"",
            @"native_page_url": self.URL.absoluteString ?: @""
        }, path);
        AddSpeedHackScheduleEndIfNoVisibleParticipants(path, @"remaining_participants_hidden");
    }
}
@end

__attribute__((constructor))
static void AdSpeedInit(void)
{
    @autoreleasepool {
        Class avPlayerClass = objc_getClass("AVPlayer");
        if (avPlayerClass) {
            SwizzleInstanceMethod(avPlayerClass, @selector(setRate:), @selector(adspeed_setRate:));
            SwizzleInstanceMethod(avPlayerClass, @selector(rate), @selector(adspeed_rate));
        }

        Class wkWebViewClass = objc_getClass("WKWebView");
        if (wkWebViewClass) {
            SwizzleInstanceMethod(wkWebViewClass, @selector(loadRequest:), @selector(adspeed_loadRequest:));
            SwizzleInstanceMethod(wkWebViewClass, @selector(loadHTMLString:baseURL:), @selector(adspeed_loadHTMLString:baseURL:));
            SwizzleInstanceMethod(wkWebViewClass, @selector(loadData:MIMEType:characterEncodingName:baseURL:), @selector(adspeed_loadData:MIMEType:characterEncodingName:baseURL:));
            SwizzleInstanceMethod(wkWebViewClass, @selector(loadFileURL:allowingReadAccessToURL:), @selector(adspeed_loadFileURL:allowingReadAccessToURL:));
            SwizzleInstanceMethod(wkWebViewClass, @selector(reload), @selector(adspeed_reload));
            SwizzleInstanceMethod(wkWebViewClass, @selector(reloadFromOrigin), @selector(adspeed_reloadFromOrigin));
            SwizzleInstanceMethod(wkWebViewClass, @selector(removeFromSuperview), @selector(adspeed_removeFromSuperview));
            SwizzleInstanceMethod(wkWebViewClass, @selector(didMoveToWindow), @selector(adspeed_didMoveToWindow));
        }
    }
}

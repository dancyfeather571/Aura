// Loaded into /usr/bin/perl by SystemNowPlayingProvider. Since macOS 15.4, MediaRemote only
// answers Apple-entitled processes; perl is one, so this dylib runs inside it. Not used by the app
// process itself. Protocol: one JSON object per line on stdout; commands one per line on stdin
// (play, pause, toggle, next, previous, refresh, seek <seconds>). Exits when stdin closes.
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>

typedef void (*InfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*BoolFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*PidFn)(dispatch_queue_t, void (^)(int));
typedef void (*ClientFn)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*ClientStringFn)(id);
typedef Boolean (*SendFn)(int, CFDictionaryRef);
typedef void (*RegisterFn)(dispatch_queue_t);
typedef void (*SeekFn)(double);

static InfoFn getInfo;
static BoolFn getPlaying;
static PidFn getPID;
static ClientFn getClient;
static ClientStringFn clientBundle, clientParentBundle;
static SendFn sendCommand;
static SeekFn setElapsed;
static dispatch_queue_t queue;
static NSString *lastArtworkHash;
static BOOL fetchPending;

static void emit(NSDictionary *object) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!json) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static NSString *sha1(NSData *data) {
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static void putString(NSMutableDictionary *out, NSString *key, id value) {
    if ([value isKindOfClass:[NSString class]] && [value length] > 0) out[key] = value;
}

static void putNumber(NSMutableDictionary *out, NSString *key, id value) {
    if ([value isKindOfClass:[NSNumber class]]) out[key] = value;
}

static void emitSnapshot(NSDictionary *info, BOOL playing, int pid, id client) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"type"] = @"nowPlaying";
    if (info.count == 0) {
        out[@"empty"] = @YES;
        lastArtworkHash = nil;
        emit(out);
        return;
    }
    putString(out, @"title", info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
    putString(out, @"artist", info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
    putString(out, @"album", info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
    putNumber(out, @"duration", info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
    putNumber(out, @"elapsed", info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
    putNumber(out, @"rate", info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
    id identifier = info[@"kMRMediaRemoteNowPlayingInfoContentItemIdentifier"] ?: info[@"kMRMediaRemoteNowPlayingInfoUniqueIdentifier"];
    if (identifier) out[@"id"] = [identifier description];
    id timestamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if ([timestamp isKindOfClass:[NSDate class]]) out[@"timestamp"] = @([timestamp timeIntervalSince1970]);
    out[@"playing"] = @(playing);

    NSString *bundle = nil;
    if (client && clientParentBundle) bundle = (__bridge NSString *)clientParentBundle(client);
    if (!bundle.length && client && clientBundle) bundle = (__bridge NSString *)clientBundle(client);
    NSRunningApplication *app = pid > 0 ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid] : nil;
    if (!bundle.length) bundle = app.bundleIdentifier;
    putString(out, @"bundle", bundle);
    putString(out, @"appName", app.localizedName);
    if (pid > 0) out[@"pid"] = @(pid);

    id artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    if ([artwork isKindOfClass:[NSData class]] && [artwork length] > 0) {
        NSString *hash = sha1(artwork);
        out[@"artworkHash"] = hash;
        if (![hash isEqualToString:lastArtworkHash]) {
            out[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
            lastArtworkHash = hash;
        }
    } else {
        lastArtworkHash = nil;
    }
    emit(out);
}

static void fetchNow(void) {
    getInfo(queue, ^(CFDictionaryRef cfInfo) {
        NSDictionary *info = [(__bridge NSDictionary *)cfInfo copy];
        getPlaying(queue, ^(Boolean playing) {
            getPID(queue, ^(int pid) {
                if (!getClient) { emitSnapshot(info, playing, pid, nil); return; }
                getClient(queue, ^(id client) { emitSnapshot(info, playing, pid, client); });
            });
        });
    });
}

// MediaRemote fires several notifications per change; coalesce them into one fetch.
static void scheduleFetch(void) {
    dispatch_async(queue, ^{
        if (fetchPending) return;
        fetchPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), queue, ^{
            fetchPending = NO;
            fetchNow();
        });
    });
}

static void handleCommand(NSString *line) {
    NSDictionary<NSString *, NSNumber *> *codes = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"previous": @5};
    if ([line isEqualToString:@"refresh"]) { scheduleFetch(); return; }
    if ([line hasPrefix:@"seek "] && setElapsed) { setElapsed([[line substringFromIndex:5] doubleValue]); scheduleFetch(); return; }
    NSNumber *code = codes[line];
    if (!code) { emit(@{@"type": @"error", @"message": [@"unknown command: " stringByAppendingString:line]}); return; }
    Boolean ok = sendCommand(code.intValue, NULL);
    if (!ok) emit(@{@"type": @"error", @"message": [@"command rejected: " stringByAppendingString:line]});
}

__attribute__((visibility("default")))
void auralis_nowplaying_run(void *perlInterpreter, void *perlCV) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) { emit(@{@"type": @"fatal", @"message": @"MediaRemote framework not found"}); exit(2); }
    getInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getPID = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
    getClient = dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    clientBundle = dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
    clientParentBundle = dlsym(mr, "MRNowPlayingClientGetParentAppBundleIdentifier");
    sendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(mr, "MRMediaRemoteSetElapsedTime");
    RegisterFn registerNotifications = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPlaying || !getPID || !sendCommand || !registerNotifications) {
        emit(@{@"type": @"fatal", @"message": @"Required MediaRemote symbols are missing on this macOS version"});
        exit(3);
    }
    signal(SIGPIPE, SIG_DFL);
    queue = dispatch_queue_create("auralis.nowplaying", DISPATCH_QUEUE_SERIAL);
    registerNotifications(queue);
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) { scheduleFetch(); }];
    }
    emit(@{@"type": @"ready"});
    scheduleFetch();

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        char buffer[512];
        while (fgets(buffer, sizeof buffer, stdin)) {
            NSString *line = [[NSString stringWithUTF8String:buffer] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (line.length) dispatch_async(queue, ^{ handleCommand(line); });
        }
        exit(0); // Parent app went away.
    });
    CFRunLoopRun();
}

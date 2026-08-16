#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const ITHandledRequestKey = @"com.icechui.infuse-trakt.handled";
static NSString * const ITConfigBundlePath = @"/Library/Application Support/InfuseTrakt/InfuseTrakt.bundle";
static NSString * const ITConfigFileName = @"InfuseTrakt";
static NSString * const ITTargetHost = @"trakt.icechui.com";
static NSArray<NSString *> *ITSourceHosts(void) {
    // Infuse 8.5.1 uses apiz.trakt.tv. Keep the older public hosts for
    // compatibility with previous Infuse releases.
    return @[@"apiz.trakt.tv", @"api.trakt.tv", @"auth.trakt.tv"];
}

@interface InfuseTraktURLProtocol : NSURLProtocol
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, strong) NSURLSessionDataTask *task;
@property(atomic, assign, getter=isStopped) BOOL stopped;
@end

@interface InfuseTraktURLProtocolDelegate : NSObject <NSURLSessionDataDelegate>
@property(nonatomic, weak) InfuseTraktURLProtocol *owner;
@end

static NSString *ITTrimmedKey(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || [trimmed rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    return trimmed;
}

static NSString *ITInfuseKey(void) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];

    // cyan/IPA injection copies companion bundles into the application root.
    // Prefer that jailed-app-safe location before jailbreak filesystem paths.
    NSString *appBundlePath = [[NSBundle mainBundle] pathForResource:@"InfuseTrakt" ofType:@"bundle"];
    if (appBundlePath != nil) {
        NSBundle *appConfigBundle = [NSBundle bundleWithPath:appBundlePath];
        NSString *appBundleConfig = [appConfigBundle pathForResource:ITConfigFileName ofType:@"plist"];
        if (appBundleConfig != nil) {
            [paths addObject:appBundleConfig];
        }
    }

    NSBundle *configBundle = [NSBundle bundleWithPath:ITConfigBundlePath];
    NSString *bundleConfig = [configBundle pathForResource:ITConfigFileName ofType:@"plist"];
    if (bundleConfig != nil) {
        [paths addObject:bundleConfig];
    }

    // These fallbacks make development installs possible while keeping the
    // production location a separate companion bundle, not app source code.
    NSString *supportConfig = @"/Library/Application Support/InfuseTrakt/InfuseTrakt.plist";
    if (![paths containsObject:supportConfig]) {
        [paths addObject:supportConfig];
    }
    NSString *classBundleConfig = [[NSBundle bundleForClass:[InfuseTraktURLProtocol class]] pathForResource:ITConfigFileName ofType:@"plist"];
    if (classBundleConfig != nil && ![paths containsObject:classBundleConfig]) {
        [paths addObject:classBundleConfig];
    }

    for (NSString *path in paths) {
        NSDictionary *config = [NSDictionary dictionaryWithContentsOfFile:path];
        NSString *key = ITTrimmedKey(config[@"InfuseKey"] ?: config[@"X-Infuse-Key"]);
        if (key != nil) {
            return key;
        }
    }
    return nil;
}

static BOOL ITIsSourceRequest(NSURLRequest *request) {
    NSURL *URL = request.URL;
    if (URL == nil || [URL.scheme caseInsensitiveCompare:@"https"] != NSOrderedSame) {
        return NO;
    }
    for (NSString *sourceHost in ITSourceHosts()) {
        if ([URL.host caseInsensitiveCompare:sourceHost] == NSOrderedSame) {
            return YES;
        }
    }
    return NO;
}

static NSURLRequest *ITRewrittenRequest(NSURLRequest *request, NSString *key) {
    NSURLComponents *components = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];
    components.scheme = @"https";
    components.host = ITTargetHost;
    components.port = nil;

    NSMutableURLRequest *rewritten = [request mutableCopy];
    rewritten.URL = components.URL;
    // setValue:forHTTPHeaderField: is case-insensitive and keeps all other
    // original headers untouched.
    [rewritten setValue:nil forHTTPHeaderField:@"Host"];
    [rewritten setValue:key forHTTPHeaderField:@"X-Infuse-Key"];
    [NSURLProtocol setProperty:@YES forKey:ITHandledRequestKey inRequest:rewritten];
    return rewritten;
}

static NSURLSessionConfiguration *ITConfigurationWithoutProtocol(void) {
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSMutableArray *classes = [NSMutableArray array];
    for (Class protocolClass in configuration.protocolClasses) {
        if (protocolClass != [InfuseTraktURLProtocol class]) {
            [classes addObject:protocolClass];
        }
    }
    configuration.protocolClasses = classes;
    return configuration;
}

static void ITAddProtocolClass(NSURLSessionConfiguration *configuration) {
    NSMutableArray *classes = [NSMutableArray arrayWithObject:[InfuseTraktURLProtocol class]];
    for (Class protocolClass in configuration.protocolClasses) {
        if (protocolClass != [InfuseTraktURLProtocol class]) {
            [classes addObject:protocolClass];
        }
    }
    configuration.protocolClasses = classes;
}

static IMP ITOriginalDefaultConfiguration;
static IMP ITOriginalEphemeralConfiguration;
static IMP ITOriginalBackgroundConfiguration;

static NSURLSessionConfiguration *ITDefaultConfiguration(id self, SEL selector) {
    NSURLSessionConfiguration *configuration = ((NSURLSessionConfiguration *(*)(id, SEL))ITOriginalDefaultConfiguration)(self, selector);
    ITAddProtocolClass(configuration);
    return configuration;
}

static NSURLSessionConfiguration *ITEphemeralConfiguration(id self, SEL selector) {
    NSURLSessionConfiguration *configuration = ((NSURLSessionConfiguration *(*)(id, SEL))ITOriginalEphemeralConfiguration)(self, selector);
    ITAddProtocolClass(configuration);
    return configuration;
}

static NSURLSessionConfiguration *ITBackgroundConfiguration(id self, SEL selector, NSString *identifier) {
    NSURLSessionConfiguration *configuration = ((NSURLSessionConfiguration *(*)(id, SEL, NSString *))ITOriginalBackgroundConfiguration)(self, selector, identifier);
    ITAddProtocolClass(configuration);
    return configuration;
}

@implementation InfuseTraktURLProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if ([NSURLProtocol propertyForKey:ITHandledRequestKey inRequest:request] != nil) {
        return NO;
    }
    return ITIsSourceRequest(request);
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    self.stopped = NO;
    NSString *key = ITInfuseKey();
    if (key == nil) {
        NSError *error = [NSError errorWithDomain:@"com.icechui.infuse-trakt" code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"InfuseTrakt config is missing InfuseKey"
        }];
        [self.client URLProtocol:self didFailWithError:error];
        return;
    }

    NSURLRequest *rewritten = ITRewrittenRequest(self.request, key);
    if (rewritten.URL == nil) {
        NSError *error = [NSError errorWithDomain:@"com.icechui.infuse-trakt" code:2 userInfo:@{
            NSLocalizedDescriptionKey: @"Unable to construct rewritten Trakt URL"
        }];
        [self.client URLProtocol:self didFailWithError:error];
        return;
    }

    NSURLSessionConfiguration *configuration = ITConfigurationWithoutProtocol();
    InfuseTraktURLProtocolDelegate *delegate = [InfuseTraktURLProtocolDelegate new];
    delegate.owner = self;
    self.session = [NSURLSession sessionWithConfiguration:configuration delegate:delegate delegateQueue:nil];
    self.task = [self.session dataTaskWithRequest:rewritten];
    [self.task resume];
}

- (void)stopLoading {
    self.stopped = YES;
    [self.task cancel];
    [self.session invalidateAndCancel];
    self.task = nil;
    self.session = nil;
}

@end

@implementation InfuseTraktURLProtocolDelegate

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))completionHandler {
    InfuseTraktURLProtocol *owner = self.owner;
    if (owner == nil || owner.isStopped) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    [owner.client URLProtocol:owner didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    InfuseTraktURLProtocol *owner = self.owner;
    if (owner != nil && !owner.isStopped) {
        [owner.client URLProtocol:owner didLoadData:data];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    InfuseTraktURLProtocol *owner = self.owner;
    if (owner != nil && !owner.isStopped) {
        if (error != nil) {
            [owner.client URLProtocol:owner didFailWithError:error];
        } else {
            [owner.client URLProtocolDidFinishLoading:owner];
        }
    }
    [session finishTasksAndInvalidate];
    owner.task = nil;
    owner.session = nil;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    // The self-hosted API has no redirect contract. Refusing redirects prevents
    // X-Infuse-Key from being forwarded to a different origin after a proxy or
    // application misconfiguration.
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential * _Nullable credential))completionHandler {
    completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

@end

__attribute__((constructor))
static void InfuseTraktInitialize(void) {
    @autoreleasepool {
        [NSURLProtocol registerClass:[InfuseTraktURLProtocol class]];

        Class configurationClass = [NSURLSessionConfiguration class];
        Class metaClass = object_getClass(configurationClass);
        Method defaultMethod = class_getClassMethod(configurationClass, @selector(defaultSessionConfiguration));
        Method ephemeralMethod = class_getClassMethod(configurationClass, @selector(ephemeralSessionConfiguration));
        Method backgroundMethod = class_getClassMethod(configurationClass, @selector(backgroundSessionConfigurationWithIdentifier:));

        if (defaultMethod != NULL) {
            ITOriginalDefaultConfiguration = method_setImplementation(defaultMethod, (IMP)ITDefaultConfiguration);
        }
        if (ephemeralMethod != NULL) {
            ITOriginalEphemeralConfiguration = method_setImplementation(ephemeralMethod, (IMP)ITEphemeralConfiguration);
        }
        if (backgroundMethod != NULL) {
            ITOriginalBackgroundConfiguration = method_setImplementation(backgroundMethod, (IMP)ITBackgroundConfiguration);
        }
        (void)metaClass;
    }
}

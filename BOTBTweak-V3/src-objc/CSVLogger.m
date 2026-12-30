//
//  CSVLogger.m
//  BOTBTweak V3
//
//  NOTE: the v2 upload of this file was corrupted (truncated receiver
//  tokens on three lines — it could never compile). This is the repaired
//  and extended v3 implementation.
//

#import "CSVLogger.h"

@interface CSVLogger ()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSURL *fileURL;
@property (nonatomic, strong) NSURL *detURL;
@end

@implementation CSVLogger

+ (instancetype)shared {
    static CSVLogger *sharedLogger = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedLogger = [[CSVLogger alloc] init];
    });
    return sharedLogger;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.zai.botbtweak.csvlogger", DISPATCH_QUEUE_SERIAL);
        NSArray *documents = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                                                                    inDomains:NSUserDomainMask];
        NSURL *docs = documents.firstObject ?: [NSURL fileURLWithPath:NSTemporaryDirectory()];
        _fileURL = [docs URLByAppendingPathComponent:@"botb_coordinates.csv"];
        _detURL  = [docs URLByAppendingPathComponent:@"botb_detections.csv"];

        if (![[NSFileManager defaultManager] fileExistsAtPath:_fileURL.path]) {
            NSString *header = @"timestamp,source,x,y\n";
            [header writeToFile:_fileURL.path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        if (![[NSFileManager defaultManager] fileExistsAtPath:_detURL.path]) {
            NSString *header = @"timestamp,mode,percent_x,percent_y,natural_x,natural_y,"
                                "natural_w,natural_h,confidence,uncertainty,"
                                "image,players,horizon_y,grass_fraction\n";
            [header writeToFile:_detURL.path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    }
    return self;
}

- (NSURL *)coordinatesURL { return self.fileURL; }
- (NSURL *)detectionsURL  { return self.detURL; }

- (void)logSource:(NSString *)source x:(double)x y:(double)y {
    NSString *file = self.fileURL.path;
    dispatch_async(self.queue, ^{
        static NSDateFormatter *formatter = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            formatter = [[NSDateFormatter alloc] init];
            formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
            formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.timeZone = [NSTimeZone timeZoneWithName:@"UTC"];
        });
        NSString *line = [NSString stringWithFormat:@"%@,%@,%.2f,%.2f\n",
                          [formatter stringFromDate:[NSDate date]], source, x, y];
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:file];
        if (!handle) return;
        [handle seekToEndOfFile];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    });
}

- (void)logDetectionMode:(NSString *)mode
                 percentX:(double)px percentY:(double)py
               naturalX:(double)nx naturalY:(double)ny
             naturalW:(double)nw naturalH:(double)nh
             confidence:(double)conf
            uncertainty:(double)unc
                  source:(NSString *)srcFingerprint
                 persons:(int)persons
                 horizon:(double)horizonY
                  grass:(double)grassFraction {
    NSString *file = self.detURL.path;
    dispatch_async(self.queue, ^{
        static NSDateFormatter *formatter = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            formatter = [[NSDateFormatter alloc] init];
            formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
            formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.timeZone = [NSTimeZone timeZoneWithName:@"UTC"];
        });
        NSString *cleanSrc = [srcFingerprint ?: @"" stringByReplacingOccurrencesOfString:@"," withString:@";"];
        if (cleanSrc.length > 120) cleanSrc = [cleanSrc substringFromIndex:cleanSrc.length - 120];
        NSString *line = [NSString stringWithFormat:
            @"%@,%@,%.2f,%.2f,%.1f,%.1f,%.0f,%.0f,%.3f,%.3f,%@,%d,%.3f,%.3f\n",
            [formatter stringFromDate:[NSDate date]], mode, px, py, nx, ny, nw, nh,
            conf, unc, cleanSrc, persons, horizonY, grassFraction];
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:file];
        if (!handle) return;
        [handle seekToEndOfFile];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    });
}

@end

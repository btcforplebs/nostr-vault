#import "TouchSynth.h"
#import <XCTest/XCTest.h>

// Private XCTest classes (present in every Xcode since 10).
@interface XCPointerEventPath : NSObject
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
@end

@interface XCSynthesizedEventRecord : NSObject
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(long long)orientation;
- (void)addPointerEventPath:(XCPointerEventPath *)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

@implementation TouchSynthFinger
@end

@implementation TouchSynth
+ (BOOL)play:(NSArray<TouchSynthFinger *> *)fingers error:(NSError **)error {
    XCSynthesizedEventRecord *record =
        [[NSClassFromString(@"XCSynthesizedEventRecord") alloc] initWithName:@"clean-tap" interfaceOrientation:1];
    for (TouchSynthFinger *f in fingers) {
        XCPointerEventPath *path =
            [[NSClassFromString(@"XCPointerEventPath") alloc] initForTouchAtPoint:f.start offset:f.at];
        for (NSUInteger i = 0; i < f.movePoints.count; i++) {
            [path moveToPoint:f.movePoints[i].CGPointValue atOffset:f.moveTimes[i].doubleValue];
        }
        [path liftUpAtOffset:f.liftAt];
        [record addPointerEventPath:path];
    }
    return [record synthesizeWithError:error];
}
@end

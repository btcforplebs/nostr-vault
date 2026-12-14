#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// One finger: down at `start` at `at` seconds, through `moves` (each a point
/// and its time), up at `liftAt`.
@interface TouchSynthFinger : NSObject
@property (nonatomic) CGPoint start;
@property (nonatomic) double at;
@property (nonatomic, copy) NSArray<NSValue *> *movePoints;
@property (nonatomic, copy) NSArray<NSNumber *> *moveTimes;
@property (nonatomic) double liftAt;
@end

/// Plays fingers as one synthesized event record, so a later finger lands
/// while an earlier fling still coasts. XCUITest's own gestures wait for the
/// app to go idle first, so they can never touch a moving list.
@interface TouchSynth : NSObject
+ (BOOL)play:(NSArray<TouchSynthFinger *> *)fingers error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END

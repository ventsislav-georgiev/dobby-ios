// #1099: music visuals for a TV, drawn with projectM and encoded as video. macOS only; MacVisuals.swift is its one user
// (the app target's bridging header on macOS). Nothing here touches the network, and nothing is logged.
#import <Foundation/Foundation.h>
#if TARGET_OS_OSX
#include "SoundRing.h" // #1112: MacSound.swift reads it through this bridging header
#endif

NS_ASSUME_NONNULL_BEGIN

/// One TV's drawing: an OpenGL context, two projectM instances (the shown effect, and the next one made ready aside),
/// the flash limiter and a hardware encoder. All of it exists from a successful init to close.
@interface VisualsDrawer : NSObject

/// The seq of the levels it answers, the effect in it, whether it is a key picture, the decoder's settings (empty
/// unless key) and the picture, both Annex B. Called on the encoder's thread.
@property (copy, nullable) void (^picture)(uint32_t seq, uint32_t effect, BOOL key, NSData *settings, NSData *data);
/// Whether an effect loaded. Called on the loading thread. An effect replaced by a newer one before its turn has no answer.
@property (copy, nullable) void (^effect)(uint32_t effect, BOOL ok);
/// Drawing or encoding broke; the owner closes. Called on any thread.
@property (copy, nullable) void (^failed)(void);

/// nil when this Mac cannot draw or encode it.
- (nullable instancetype)initWithWidth:(int)width height:(int)height fps:(int)fps hevc:(BOOL)hevc bitrate:(int)bitrate
                              textures:(NSString *)folder NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Makes the effect ready in the background, then shows it, blended over `seconds`. The newest waiting one wins.
- (void)load:(NSData *)text effect:(uint32_t)effect blend:(float)seconds;
/// Asks for one picture from 32 loudness bytes. `unsent`: bytes of pictures the TV has not taken yet; more than 50 ms of
/// them, and this picture is left out before it is encoded, so the video itself never breaks.
- (void)levels:(NSData *)levels seq:(uint32_t)seq unsent:(NSInteger)unsent;
- (void)wantKey;
/// How hard the beat hits in the next picture, 0 to 1: it comes a little nearer and brighter.
- (void)pulse:(float)hard;
/// #1109: the line sung from now on, over the picture; the one before comes apart into the effect. Empty: none.
- (void)words:(NSString *)line;
- (void)setBitrate:(int)bitrate;
/// Pictures left out because the TV had not taken the ones before.
@property (readonly) NSInteger leftOut;
/// Stops the threads and frees everything; no block is called once it returns. Not on a thread the blocks run on.
- (void)close;
@end

NS_ASSUME_NONNULL_END

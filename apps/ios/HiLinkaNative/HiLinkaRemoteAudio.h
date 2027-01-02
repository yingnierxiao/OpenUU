#import <Foundation/Foundation.h>
extern "C" {
void *hilinka_ios_audio_create(void);
void hilinka_ios_audio_destroy(void *handle);
void hilinka_ios_audio_mute(void *handle, bool muted);
void hilinka_ios_audio_submit(void *handle, uint8_t codec, uint8_t flags, uint8_t channels, uint32_t rate, uint64_t timestamp, const uint8_t *bytes, size_t length);
}

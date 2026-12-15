#ifndef CUBE_SCENE_H
#define CUBE_SCENE_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Emit one complete frame (state, 12 triangles, END_FRAME) through tsr_emit(). */
void cube_scene_frame(uint32_t frame);
/* Just the DRAW of the cube (geometry registers already set). */
void cube_scene_draw(void);
#ifdef __cplusplus
}
#endif
#endif

// Engine shader: lit, for surfaces with holes, like leaves and chains. Skips the pixels
// where the texture's alpha is below alpha_cutoff, and is visible from both sides.
// Everything is in lit.hlsl, in its #ifdef CUTOUT parts. It's a shader of its own because
// code that can skip pixels limits how early the GPU can reject hidden ones, and opaque
// surfaces shouldn't pay for that.
#define CUTOUT
#include "lit.hlsl"

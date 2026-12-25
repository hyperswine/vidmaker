// Metal for vidmaker: compiles cbits/shade.metal (handed over as text) and
// renders one frame per call into 8-bit RGB. The picture is rendered at twice
// the size each way, averaged 2 x 2, tone mapped (ACES fit) and sRGB encoded
// here, as Vidmaker.Render does. Apple silicon only: render targets are read
// back from shared memory. One call at a time per context.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { SHADOW_SIZE = 1024, MAX_SHADOWS = 4 };

@interface VMContext : NSObject
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, strong) id<MTLCommandQueue> queue;
@property(nonatomic, strong) id<MTLRenderPipelineState> surfacePipeline, depthPipeline, mirrorPipeline, framePipeline;
@property(nonatomic, strong) id<MTLDepthStencilState> nearest;
@property(nonatomic, strong) id<MTLTexture> shadow, shadowDepth, world, backdrop;
@property(nonatomic, strong) NSArray<id<MTLTexture>> *surface, *mirrorSurface;
@property(nonatomic, strong) id<MTLTexture> depth, mirror, frame;
@property(nonatomic) int bw, bh, skyW, skyH;
@property(nonatomic) float *pixels;
@end

@implementation VMContext
- (void)dealloc { free(_pixels); }
@end

static void *fail(char *err, int errlen, NSString *what, NSError *e) {
  NSString *s = e ? [NSString stringWithFormat:@"%@: %@", what, e.localizedDescription] : what;
  if (err && errlen > 0) { strncpy(err, s.UTF8String, (size_t)errlen - 1); err[errlen - 1] = 0; }
  return NULL;
}

static id<MTLTexture> texture(VMContext *c, MTLPixelFormat format, int w, int h, int layers, MTLTextureUsage usage, BOOL shared) {
  MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:(NSUInteger)w height:(NSUInteger)h mipmapped:NO];
  if (layers > 0) { d.textureType = MTLTextureType2DArray; d.arrayLength = (NSUInteger)layers; }
  d.usage = usage;
  d.storageMode = shared ? MTLStorageModeShared : MTLStorageModePrivate;
  return [c.device newTextureWithDescriptor:d];
}

static id<MTLRenderPipelineState> pipeline(VMContext *c, id<MTLLibrary> lib, NSString *vs, NSString *fs,
                                           int colours, MTLPixelFormat format, BOOL depth, NSError **e) {
  MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
  d.vertexFunction = [lib newFunctionWithName:vs];
  d.fragmentFunction = [lib newFunctionWithName:fs];
  for (int i = 0; i < colours; i++) d.colorAttachments[i].pixelFormat = format;
  if (depth) d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
  return [c.device newRenderPipelineStateWithDescriptor:d error:e];
}

void *vm_create(const char *shader, char *err, int errlen) {
  @autoreleasepool {
    VMContext *c = [VMContext new];
    c.device = MTLCreateSystemDefaultDevice();
    if (!c.device) return fail(err, errlen, @"no Metal device on this machine", nil);
    NSError *e = nil;
    id<MTLLibrary> lib = [c.device newLibraryWithSource:[NSString stringWithUTF8String:shader] options:nil error:&e];
    if (!lib) return fail(err, errlen, @"shade.metal", e);
    MTLPixelFormat f = MTLPixelFormatRGBA32Float;
    if (!(c.surfacePipeline = pipeline(c, lib, @"vs_geom", @"fs_surface", 3, f, YES, &e))) return fail(err, errlen, @"surface pipeline", e);
    if (!(c.depthPipeline = pipeline(c, lib, @"vs_geom", @"fs_depth", 1, MTLPixelFormatR32Float, YES, &e))) return fail(err, errlen, @"shadow pipeline", e);
    if (!(c.mirrorPipeline = pipeline(c, lib, @"vs_full", @"fs_mirror", 1, f, NO, &e))) return fail(err, errlen, @"mirror pipeline", e);
    if (!(c.framePipeline = pipeline(c, lib, @"vs_full", @"fs_frame", 1, f, NO, &e))) return fail(err, errlen, @"frame pipeline", e);
    MTLDepthStencilDescriptor *ds = [MTLDepthStencilDescriptor new];
    ds.depthCompareFunction = MTLCompareFunctionGreater;   // reversed depth
    ds.depthWriteEnabled = YES;
    c.nearest = [c.device newDepthStencilStateWithDescriptor:ds];
    c.queue = [c.device newCommandQueue];
    MTLTextureUsage target = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    c.shadow = texture(c, MTLPixelFormatR32Float, SHADOW_SIZE, SHADOW_SIZE, MAX_SHADOWS, target, NO);
    c.shadowDepth = texture(c, MTLPixelFormatDepth32Float, SHADOW_SIZE, SHADOW_SIZE, 0, MTLTextureUsageRenderTarget, NO);
    return (__bridge_retained void *)c;
  }
}

void vm_destroy(void *context) {
  if (context) { VMContext *c = (__bridge_transfer VMContext *)context; c = nil; }
}

static void resize(VMContext *c, int bw, int bh) {
  if (c.bw == bw && c.bh == bh) return;
  MTLPixelFormat f = MTLPixelFormatRGBA32Float;
  MTLTextureUsage target = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  NSMutableArray *a = [NSMutableArray new], *b = [NSMutableArray new];
  for (int i = 0; i < 3; i++) { [a addObject:texture(c, f, bw, bh, 0, target, NO)]; [b addObject:texture(c, f, bw, bh, 0, target, NO)]; }
  c.surface = a; c.mirrorSurface = b;
  c.depth = texture(c, MTLPixelFormatDepth32Float, bw, bh, 0, MTLTextureUsageRenderTarget, NO);
  c.mirror = texture(c, f, bw / 2, bh / 2, 0, target, NO);
  c.frame = texture(c, f, bw, bh, 0, target, YES);
  free(c.pixels);
  c.pixels = malloc((size_t)bw * (size_t)bh * 4 * sizeof(float));
  c.bw = bw; c.bh = bh;
}

static id<MTLBuffer> floats(VMContext *c, const float *data, int count) {
  static const float none[16] = {0};
  if (count <= 0) { data = none; count = 16; }
  return [c.device newBufferWithBytes:data length:(NSUInteger)count * sizeof(float) options:MTLResourceStorageModeShared];
}

// Draw the triangles into a surface buffer (or a shadow map layer).
static void geometry(VMContext *c, id<MTLCommandBuffer> cb, NSArray<id<MTLTexture>> *targets, int layer, id<MTLTexture> depth,
                     id<MTLRenderPipelineState> state, id<MTLBuffer> verts, int nverts, id<MTLBuffer> scene, id<MTLBuffer> shadows,
                     float mirrored, float camera) {
  MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
  for (NSUInteger i = 0; i < targets.count; i++) {
    rp.colorAttachments[i].texture = targets[i];
    if (layer >= 0) rp.colorAttachments[i].slice = (NSUInteger)layer;
    rp.colorAttachments[i].loadAction = MTLLoadActionClear;
    rp.colorAttachments[i].storeAction = MTLStoreActionStore;
    // Nothing there: depth 1e30 (first target's alpha), object -1 (second's).
    rp.colorAttachments[i].clearColor = i == 1 ? MTLClearColorMake(0, 0, 0, -1) : MTLClearColorMake(1e30, 0, 0, 1e30);
  }
  rp.depthAttachment.texture = depth;
  rp.depthAttachment.loadAction = MTLLoadActionClear;
  rp.depthAttachment.storeAction = MTLStoreActionDontCare;
  rp.depthAttachment.clearDepth = 0;
  id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
  if (nverts > 0) {
    float pass[4] = {mirrored, camera, 0, 0};
    [e setRenderPipelineState:state];
    [e setDepthStencilState:c.nearest];
    [e setVertexBuffer:verts offset:0 atIndex:0];
    [e setVertexBuffer:scene offset:0 atIndex:1];
    [e setVertexBuffer:shadows offset:0 atIndex:2];
    [e setVertexBytes:pass length:sizeof pass atIndex:3];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:(NSUInteger)nverts];
  }
  [e endEncoding];
}

static unsigned char toByte(double exposure, double x) {
  double v = x * exposure;
  double a = (v * (2.51 * v + 0.03)) / (v * (2.43 * v + 0.59) + 0.14);
  double s = a <= 0.0031308 ? 12.92 * a : 1.055 * pow(a > 0 ? a : 0, 1 / 2.4) - 0.055;
  long r = lrint(s * 255);
  return (unsigned char)(r < 0 ? 0 : r > 255 ? 255 : r);
}

// Returns 0, or -1 with a message in err. `out` takes w * h * 3 bytes.
int vm_render(void *context, int w, int h,
              const float *verts, int nverts,
              const float *scene, int nscene, const float *lights, int nlights,
              const float *shadows, int nshadows, const float *objects, int nobjects,
              const float *world, const float *backdrop, int skyW, int skyH,
              double exposure, unsigned char *out, char *err, int errlen) {
  @autoreleasepool {
    VMContext *c = (__bridge VMContext *)context;
    int bw = 2 * w, bh = 2 * h;
    resize(c, bw, bh);
    if (c.skyW != skyW || c.skyH != skyH) {
      c.world = texture(c, MTLPixelFormatRGBA32Float, skyW, skyH, 0, MTLTextureUsageShaderRead, YES);
      c.backdrop = texture(c, MTLPixelFormatRGBA32Float, skyW, skyH, 0, MTLTextureUsageShaderRead, YES);
      c.skyW = skyW; c.skyH = skyH;
    }
    MTLRegion sky = MTLRegionMake2D(0, 0, (NSUInteger)skyW, (NSUInteger)skyH);
    [c.world replaceRegion:sky mipmapLevel:0 withBytes:world bytesPerRow:(NSUInteger)skyW * 16];
    [c.backdrop replaceRegion:sky mipmapLevel:0 withBytes:backdrop bytesPerRow:(NSUInteger)skyW * 16];

    id<MTLBuffer> V = floats(c, verts, nverts * 13), S = floats(c, scene, nscene), L = floats(c, lights, nlights * 24);
    id<MTLBuffer> H = floats(c, shadows, nshadows * 16), O = floats(c, objects, nobjects * 20);
    BOOL hasFloor = nscene > 16 && scene[16] > 0.5f;

    id<MTLCommandBuffer> cb = [c.queue commandBuffer];
    for (int i = 0; i < nshadows && i < MAX_SHADOWS; i++)
      geometry(c, cb, @[c.shadow], i, c.shadowDepth, c.depthPipeline, V, nverts, S, H, 0, (float)i);
    geometry(c, cb, c.surface, -1, c.depth, c.surfacePipeline, V, nverts, S, H, 0, -1);
    if (hasFloor) geometry(c, cb, c.mirrorSurface, -1, c.depth, c.surfacePipeline, V, nverts, S, H, 1, -1);

    for (int pass = hasFloor ? 0 : 1; pass < 2; pass++) {
      MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
      rp.colorAttachments[0].texture = pass == 0 ? c.mirror : c.frame;
      rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
      rp.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
      [e setRenderPipelineState:pass == 0 ? c.mirrorPipeline : c.framePipeline];
      [e setFragmentBuffer:S offset:0 atIndex:0];
      [e setFragmentBuffer:L offset:0 atIndex:1];
      [e setFragmentBuffer:H offset:0 atIndex:2];
      [e setFragmentBuffer:O offset:0 atIndex:3];
      NSArray<id<MTLTexture>> *g = pass == 0 ? c.mirrorSurface : c.surface;
      for (NSUInteger i = 0; i < 3; i++) [e setFragmentTexture:g[i] atIndex:i];
      [e setFragmentTexture:c.world atIndex:3];
      [e setFragmentTexture:c.shadow atIndex:4];
      if (pass == 1) { [e setFragmentTexture:c.mirror atIndex:5]; [e setFragmentTexture:c.backdrop atIndex:6]; }
      [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [e endEncoding];
    }
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) { fail(err, errlen, @"Metal render", cb.error); return -1; }

    float *px = c.pixels;
    [c.frame getBytes:px bytesPerRow:(NSUInteger)bw * 16 fromRegion:MTLRegionMake2D(0, 0, (NSUInteger)bw, (NSUInteger)bh) mipmapLevel:0];
    for (int y = 0; y < h; y++)
      for (int x = 0; x < w; x++) {
        const float *a = px + ((size_t)(2 * y) * (size_t)bw + (size_t)(2 * x)) * 4, *b = a + (size_t)bw * 4;
        for (int ch = 0; ch < 3; ch++)
          out[((size_t)y * (size_t)w + (size_t)x) * 3 + (size_t)ch] =
            toByte(exposure, 0.25 * ((double)a[ch] + (double)a[4 + ch] + (double)b[ch] + (double)b[4 + ch]));
      }
    return 0;
  }
}

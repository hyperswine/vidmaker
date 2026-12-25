// vidmaker's renderer on the GPU: the same picture as Vidmaker.Render, which
// is the reference. Read that module for what each step means; names match.
//
// Passes: a depth map per shadowed light; the visible surface per subpixel
// (normal, depth, object, local position, tangent); the same for the objects
// mirrored in the floor, shaded at every second subpixel; then one shading
// pass over the frame. Numbers arrive as plain float arrays laid out by
// Vidmaker.Metal: S scene, L lights, H shadow cameras, O objects, V vertices.
#include <metal_stdlib>
using namespace metal;

typedef const device float *Floats;

enum { S_CAM = 0, S_RIGHT = 3, S_UP = 6, S_FWD = 9, S_FOCAL = 12, S_BW = 13, S_BH = 14, S_NLIGHTS = 15,
       S_FLOOR = 16, S_FLOOR_F0 = 17, S_FLOOR_DIFF = 20, S_FLOOR_ROUGH = 23, S_FLOOR_ANISO = 24,
       S_FLOOR_MATTE = 25, S_OCCLUSION = 26, S_REACH = 27, S_SHADOW_SIZE = 28, S_SHADOW_BIAS = 29 };
enum { LIGHT = 24, L_CENTRE = 0, L_X = 3, L_Y = 6, L_FACING = 9, L_HALFX = 12, L_HALFY = 13, L_RADIANCE = 14,
       L_FLOOR = 17, L_SHADOW = 18 };
enum { SHADOW = 16, OBJECT = 20, VERTEX = 13 };
enum { LIGHTS_MIRRORED = 1, LIGHTS_FLOOR = 2, LIGHTS_SHADOWED = 4 };

static inline float3 f3(Floats b, int i) { return float3(b[i], b[i + 1], b[i + 2]); }

// Geometry ------------------------------------------------------------------------

struct GeomOut {
  float4 position [[position]];
  float3 normal;
  float3 local;
  float3 tangent;
  float depth;
  float object [[flat]];
};

// P[0]: 1 to mirror the objects through z = 0. P[1]: -1 for the scene's
// camera, else the index of a shadow camera.
vertex GeomOut vs_geom(uint vid [[vertex_id]], Floats V [[buffer(0)]], Floats S [[buffer(1)]],
                       Floats H [[buffer(2)]], Floats P [[buffer(3)]]) {
  int i = int(vid) * VERTEX;
  float3 flip = float3(1, 1, P[0] > 0.5 ? -1.0 : 1.0);
  float3 p = f3(V, i) * flip;
  int cam = int(P[1]);
  float3 o, r, u, f; float focal, w, h;
  if (cam < 0) {
    o = f3(S, S_CAM); r = f3(S, S_RIGHT); u = f3(S, S_UP); f = f3(S, S_FWD);
    focal = S[S_FOCAL]; w = S[S_BW]; h = S[S_BH];
  } else {
    int j = cam * SHADOW;
    o = f3(H, j); r = f3(H, j + 3); u = f3(H, j + 6); f = f3(H, j + 9);
    focal = H[j + 12]; w = S[S_SHADOW_SIZE]; h = w;
  }
  float3 d = p - o;
  float z = dot(d, f);
  GeomOut out;
  // Reversed depth: 0.1 / z, so nearer is greater and nothing nearer than 0.1 is drawn.
  out.position = float4(focal * dot(d, r) / (w / 2), focal * dot(d, u) / (h / 2), 0.1, z);
  out.normal = f3(V, i + 3) * flip;
  out.local = f3(V, i + 6);
  out.tangent = f3(V, i + 9) * flip;
  out.depth = z;
  out.object = V[i + 12];
  return out;
}

struct SurfaceOut {
  float4 normalDepth [[color(0)]];
  float4 localObject [[color(1)]];
  float4 tangent [[color(2)]];
};

fragment SurfaceOut fs_surface(GeomOut in [[stage_in]]) {
  SurfaceOut out;
  out.normalDepth = float4(in.normal, in.depth);
  out.localObject = float4(in.local, in.object);
  out.tangent = float4(in.tangent, 0);
  return out;
}

fragment float4 fs_depth(GeomOut in [[stage_in]]) { return float4(in.depth, 0, 0, 0); }

struct FullOut { float4 position [[position]]; };

vertex FullOut vs_full(uint vid [[vertex_id]]) {
  FullOut out;
  out.position = float4(float((vid << 1) & 2) * 2 - 1, float(vid & 2) * 2 - 1, 0, 1);
  return out;
}

// Shading -------------------------------------------------------------------------

struct Mat { float3 f0; float3 diffuse; float roughness; float anisotropy; };

static float hashf(long x0) {
  long x1 = long(ulong(x0 ^ (x0 >> 16)) * ulong(0x45d9f3b));
  long x2 = long(ulong(x1 ^ (x1 >> 16)) * ulong(0x45d9f3b));
  long x3 = x2 ^ (x2 >> 16);
  return float(int(x3 & 0xffffff)) / 16777216.0;
}

static float corner(long seed, long ix, long iy, long iz) {
  return 2 * hashf(seed + ix * 73856093 + iy * 19349663 + iz * 83492791) - 1;
}

static float noise3(long seed, float3 q) {
  float3 c = floor(q);
  float3 f = q - c;
  long ix = long(int(c.x)), iy = long(int(c.y)), iz = long(int(c.z));
  float3 s = f * f * (3 - 2 * f);
  float l0 = mix(mix(corner(seed, ix, iy, iz), corner(seed, ix + 1, iy, iz), s.x),
                 mix(corner(seed, ix, iy + 1, iz), corner(seed, ix + 1, iy + 1, iz), s.x), s.y);
  float l1 = mix(mix(corner(seed, ix, iy, iz + 1), corner(seed, ix + 1, iy, iz + 1), s.x),
                 mix(corner(seed, ix, iy + 1, iz + 1), corner(seed, ix + 1, iy + 1, iz + 1), s.x), s.y);
  return mix(l0, l1, s.z);
}

static float3 fresnel(Mat m, float c) {
  float x = 1 - max(0.0f, c);
  float x2 = x * x;
  return m.f0 + (x2 * x2 * x) * (float3(1) - m.f0);
}

static float smithG1(float alpha, float c) {
  return 2 * c / (c + sqrt(alpha * alpha + (1 - alpha * alpha) * c * c));
}

static float3 specular(Mat m, float3 t, float3 b, float3 n, float3 v, float3 l) {
  float nl = dot(n, l), nv = dot(n, v);
  if (nl <= 0 || nv <= 0) return float3(0);
  float3 h = normalize(v + l);
  float alpha = max(1e-4f, m.roughness * m.roughness);
  float aspect = sqrt(1 - 0.9f * m.anisotropy);
  float ax = alpha / aspect, ay = alpha * aspect;
  float hx = dot(h, t) / ax, hy = dot(h, b) / ay, hz = dot(h, n);
  float dd = hx * hx + hy * hy + hz * hz;
  float dist = 1 / (M_PI_F * ax * ay * dd * dd);
  return (dist * smithG1(alpha, nl) * smithG1(alpha, nv) / (4 * nv)) * fresnel(m, dot(v, h));
}

// The world or the backdrop: a table over azimuth and height, read with
// bilinear weights (wrapping round the azimuth).
static float3 skyAt(texture2d<float> sky, float3 d) {
  int w = int(sky.get_width()), h = int(sky.get_height());
  float u = dot(d.xy, d.xy) < 1e-12f ? 0.0f : atan2(d.y, d.x) / (2 * M_PI_F);
  u -= floor(u);
  float x = u * float(w) - 0.5f;
  float y = clamp((d.z + 1) / 2, 0.0f, 1.0f) * float(h) - 0.5f;
  float fx = floor(x), fy = floor(y);
  int x0 = ((int(fx) % w) + w) % w, x1 = (x0 + 1) % w;
  int y0 = clamp(int(fy), 0, h - 1), y1 = clamp(int(fy) + 1, 0, h - 1);
  float3 a = mix(sky.read(uint2(x0, y0)).xyz, sky.read(uint2(x1, y0)).xyz, x - fx);
  float3 b = mix(sky.read(uint2(x0, y1)).xyz, sky.read(uint2(x1, y1)).xyz, x - fx);
  return mix(a, b, y - fy);
}

// How much of shadowed light `index` reaches p: nine taps of its depth map.
static float reaches(int index, float3 p, Floats S, Floats H, texture2d_array<float> shadow) {
  int j = index * SHADOW;
  float size = S[S_SHADOW_SIZE];
  float3 d = p - f3(H, j);
  float z = dot(d, f3(H, j + 9));
  if (z <= 0) return 1;
  float x = size / 2 + H[j + 12] * dot(d, f3(H, j + 3)) / z;
  float y = size / 2 - H[j + 12] * dot(d, f3(H, j + 6)) / z;
  float lit = 0;
  for (int i = 0; i < 9; i++) {
    int ix = int(floor(x + 1.5f * float(i % 3 - 1)));
    int iy = int(floor(y + 1.5f * float(i / 3 - 1)));
    if (ix < 0 || iy < 0 || ix >= int(size) || iy >= int(size)) lit += 1;
    else if (z <= shadow.read(uint2(ix, iy), index).x + S[S_SHADOW_BIAS]) lit += 1;
  }
  return lit / 9;
}

static float lightReach(int light, int mode, float3 p, Floats S, Floats L, Floats H, texture2d_array<float> shadow) {
  int index = int(L[light * LIGHT + L_SHADOW]);
  return ((mode & LIGHTS_SHADOWED) && index >= 0) ? reaches(index, p, S, H, shadow) : 1.0f;
}

// Light leaving p toward v. worldSign: 1 for the world, -1 for the world
// mirrored through z = 0, 0 for no world.
static float3 shade(Mat m, float worldSign, int mode, float ao, long k, int cell, float3 hint,
                    float3 p, float3 n, float3 v, Floats S, Floats L, Floats H,
                    texture2d<float> world, texture2d_array<float> shadow) {
  float3 t = normalize(hint - dot(hint, n) * n);
  float3 b = cross(n, t);
  float jx = hashf(k * 2 + 1), jy = hashf(k * 2 + 2);
  int ci = cell & 1, cj = cell >> 1;
  float3 flip = float3(1, 1, (mode & LIGHTS_MIRRORED) ? -1.0 : 1.0);
  float3 skyFlip = float3(1, 1, worldSign < 0 ? -1.0 : 1.0);
  float3 matte = m.diffuse / M_PI_F;
  bool hasMatte = any(m.diffuse != float3(0));
  float alpha = max(1e-4f, m.roughness * m.roughness);
  float nv = max(1e-4f, dot(n, v));
  float3 total = float3(0);

  // The world along the reflection lobe.
  if (worldSign != 0) {
    float3 acc = float3(0);
    for (int i = 0; i < 4; i++) {
      float u1 = (float(ci + 2 * (i & 1)) + jx) / 4;
      float u2 = (float(cj + 2 * (i >> 1)) + jy) / 4;
      float th = atan(alpha * sqrt(u1 / (1 - u1 + 1e-9f)));
      float ph = 2 * M_PI_F * u2;
      float3 h = normalize((sin(th) * cos(ph)) * t + (sin(th) * sin(ph)) * b + cos(th) * n);
      float vh = dot(v, h);
      float3 l = (2 * vh) * h - v;
      float nl = dot(n, l);
      float nh = max(1e-4f, dot(n, h));
      if (vh > 0 && nl > 0)
        acc += skyAt(world, l * skyFlip) * ((smithG1(alpha, nl) * smithG1(alpha, nv) * vh / (nv * nh)) * fresnel(m, vh));
    }
    total += 0.25f * acc;
    if (hasMatte) {
      float3 sky = 0.2f * (skyAt(world, n * skyFlip) + skyAt(world, normalize(n + 0.8f * t) * skyFlip)
                           + skyAt(world, normalize(n + 0.8f * b) * skyFlip) + skyAt(world, normalize(n - 0.8f * t) * skyFlip)
                           + skyAt(world, normalize(n - 0.8f * b) * skyFlip));
      total += ao * m.diffuse * sky;
    }
  }

  // Each area light over its rectangle.
  int count = int(S[S_NLIGHTS]);
  for (int j = 0; j < count; j++) {
    int o = j * LIGHT;
    if ((mode & LIGHTS_FLOOR) && L[o + L_FLOOR] < 0.5f) continue;
    float3 centre = f3(L, o + L_CENTRE) * flip, lx = f3(L, o + L_X) * flip, ly = f3(L, o + L_Y) * flip;
    float3 facing = f3(L, o + L_FACING) * flip, radiance = f3(L, o + L_RADIANCE);
    float halfX = L[o + L_HALFX], halfY = L[o + L_HALFY];
    float dA = halfX * halfY;
    float3 acc = float3(0);
    for (int i = 0; i < 4; i++) {
      float u = (float(ci + 2 * (i & 1)) + jx) / 4;
      float w = (float(cj + 2 * (i >> 1)) + jy) / 4;
      float3 q = centre + ((2 * u - 1) * halfX) * lx + ((2 * w - 1) * halfY) * ly;
      float3 toL = q - p;
      float d2 = dot(toL, toL);
      float3 l = toL / sqrt(d2);
      float cosl = -dot(facing, l);
      if (cosl > 0) {
        float3 surface = specular(m, t, b, n, v, l);
        if (hasMatte) surface += max(0.0f, dot(n, l)) * matte;
        acc += (cosl * dA / d2) * radiance * surface;
      }
    }
    total += lightReach(j, mode, p, S, L, H, shadow) * acc;
  }
  return total;
}

static float3 dirAt(Floats S, int px, int py) {
  return f3(S, S_FWD) + ((float(px) + 0.5f - S[S_BW] / 2) / S[S_FOCAL]) * f3(S, S_RIGHT)
                      - ((float(py) + 0.5f - S[S_BH] / 2) / S[S_FOCAL]) * f3(S, S_UP);
}

// Contact shading: how many nearby visible points rise above the surface at p.
static float occlusion(int px, int py, long k, float3 p, float3 n, Floats S, texture2d<float> surface) {
  if (S[S_OCCLUSION] <= 0) return 1;
  int bw = int(S[S_BW]), bh = int(S[S_BH]);
  float reach = S[S_REACH];
  float z = max(1e-6f, dot(p - f3(S, S_CAM), f3(S, S_FWD)));
  float rpx = S[S_FOCAL] * reach / z;
  float spin = 2 * M_PI_F * hashf(k * 3 + 7);
  float acc = 0;
  for (int i = 0; i < 8; i++) {
    float r = rpx * sqrt((float(i) + 0.5f) / 8);
    float a = spin + float(i) * 2.39996f;
    int x = px + int(rint(r * cos(a))), y = py + int(rint(r * sin(a)));
    if (x < 0 || y < 0 || x >= bw || y >= bh) continue;
    float nz = surface.read(uint2(x, y)).w;
    float3 q = f3(S, S_CAM) + nz * dirAt(S, x, y);
    float hgt = dot(q - p, n);
    float dist = length(q - p);
    if (nz < 1e29f && hgt > 0.08f * reach && dist < 2.5f * reach) acc += 1 - dist / (2.5f * reach);
  }
  return 1 - S[S_OCCLUSION] * min(1.0f, 2 * acc / 8);
}

// The colour of object surface at a covered subpixel of a surface buffer.
static float3 shadeSurface(int px, int py, bool mirrored, float ao, float3 v, float3 p,
                           float4 normalDepth, float4 localObject, float4 tangent,
                           Floats S, Floats L, Floats H, Floats O,
                           texture2d<float> world, texture2d_array<float> shadow) {
  long k = long(py) * long(int(S[S_BW])) + long(px);
  int cell = (px & 1) + 2 * (py & 1);
  int o = int(localObject.w + 0.5f) * OBJECT;
  Mat m; m.f0 = f3(O, o); m.diffuse = f3(O, o + 3); m.roughness = O[o + 6]; m.anisotropy = O[o + 7];
  float bump = O[o + 8];
  float3 n = normalize(normalDepth.xyz);
  if (bump != 0) {
    float3 q = 15 * localObject.xyz;
    float3 g = noise3(1, q) * f3(O, o + 9) + noise3(2, q) * f3(O, o + 12) + noise3(3, q) * f3(O, o + 15);
    if (mirrored) g.z = -g.z;
    n = normalize(n + bump * (g - dot(g, n) * n));
  }
  return shade(m, mirrored ? -1.0 : 1.0, mirrored ? LIGHTS_MIRRORED : LIGHTS_SHADOWED, ao, k, cell,
               tangent.xyz, p, n, v, S, L, H, world, shadow);
}

// The mirrored objects, at every second subpixel each way (the floor only
// ever shows them blurred). Alpha 1 where an object is.
fragment float4 fs_mirror(FullOut in [[stage_in]], Floats S [[buffer(0)]], Floats L [[buffer(1)]],
                          Floats H [[buffer(2)]], Floats O [[buffer(3)]],
                          texture2d<float> normalDepth [[texture(0)]], texture2d<float> localObject [[texture(1)]],
                          texture2d<float> tangent [[texture(2)]], texture2d<float> world [[texture(3)]],
                          texture2d_array<float> shadow [[texture(4)]]) {
  int px = 2 * int(in.position.x), py = 2 * int(in.position.y);
  float4 lo = localObject.read(uint2(px, py));
  if (lo.w < 0) return float4(0);
  float4 nd = normalDepth.read(uint2(px, py));
  float3 p = f3(S, S_CAM) + nd.w * dirAt(S, px, py);
  float3 v = normalize(f3(S, S_CAM) - p);
  return float4(shadeSurface(px, py, true, 1, v, p, nd, lo, tangent.read(uint2(px, py)), S, L, H, O, world, shadow), 1);
}

fragment float4 fs_frame(FullOut in [[stage_in]], Floats S [[buffer(0)]], Floats L [[buffer(1)]],
                         Floats H [[buffer(2)]], Floats O [[buffer(3)]],
                         texture2d<float> normalDepth [[texture(0)]], texture2d<float> localObject [[texture(1)]],
                         texture2d<float> tangent [[texture(2)]], texture2d<float> world [[texture(3)]],
                         texture2d_array<float> shadow [[texture(4)]], texture2d<float> mirror [[texture(5)]],
                         texture2d<float> backdrop [[texture(6)]]) {
  int px = int(in.position.x), py = int(in.position.y);
  int bw = int(S[S_BW]), bh = int(S[S_BH]);
  long k = long(py) * long(bw) + long(px);
  float3 camera = f3(S, S_CAM);
  float3 d = normalize(dirAt(S, px, py));
  float4 lo = localObject.read(uint2(px, py));
  if (lo.w >= 0) {
    float4 nd = normalDepth.read(uint2(px, py));
    float3 p = camera + nd.w * dirAt(S, px, py);
    float ao = occlusion(px, py, k, p, normalize(nd.xyz), S, normalDepth);
    return float4(shadeSurface(px, py, false, ao, -d, p, nd, lo, tangent.read(uint2(px, py)), S, L, H, O, world, shadow), 1);
  }
  if (S[S_FLOOR] > 0.5f && d.z < 0 && camera.z > 0) {
    float3 p = camera + (-camera.z / d.z) * d;
    float3 n = float3(0, 0, 1), v = -d;
    Mat m; m.f0 = f3(S, S_FLOOR_F0); m.diffuse = f3(S, S_FLOOR_DIFF);
    m.roughness = S[S_FLOOR_ROUGH]; m.anisotropy = S[S_FLOOR_ANISO];
    int cell = (px & 1) + 2 * (py & 1);
    // The reflection, blurred: 25 taps on the half-density mirror buffer.
    float3 sum = float3(0); int found = 0;
    for (int i = 0; i < 25; i++) {
      int x = ((px + 2 * (i % 5 - 2)) >> 1) * 2, y = ((py + 2 * (i / 5 - 2)) >> 1) * 2;
      if (x < 0 || y < 0 || x >= bw || y >= bh) continue;
      float4 c = mirror.read(uint2(x / 2, y / 2));
      if (c.w > 0.5f) { sum += c.xyz; found++; }
    }
    float3 glossy;
    if (found > 0) {
      float weight = m.f0.x + (1 - m.f0.x) * pow(1 - max(0.0f, dot(n, v)), 5.0f);
      glossy = weight * (sum / 25) + shade(m, 0, LIGHTS_FLOOR, 1, k, cell, float3(1, 0, 0), p, n, v, S, L, H, world, shadow);
    } else {
      glossy = shade(m, 1, LIGHTS_FLOOR | LIGHTS_SHADOWED, 1, k, cell, float3(1, 0, 0), p, n, v, S, L, H, world, shadow);
    }
    float3 pool = float3(0);
    int count = int(S[S_NLIGHTS]);
    for (int j = 0; j < count; j++) {
      int o = j * LIGHT;
      if (L[o + L_FLOOR] < 0.5f) continue;
      float3 toL = f3(L, o + L_CENTRE) - p;
      float dd = dot(toL, toL);
      float3 l = normalize(toL);
      pool += (lightReach(j, LIGHTS_SHADOWED, p, S, L, H, shadow) * max(0.0f, dot(n, l)) * max(0.0f, -dot(f3(L, o + L_FACING), l))
               * (4 * L[o + L_HALFX] * L[o + L_HALFY]) / dd) * f3(L, o + L_RADIANCE);
    }
    float3 sky = occlusion(px, py, k, p, n, S, normalDepth) * skyAt(world, n);
    return float4(glossy + (S[S_FLOOR_MATTE] / M_PI_F) * pool + S[S_FLOOR_MATTE] * sky, 1);
  }
  return float4(skyAt(backdrop, d), 1);
}

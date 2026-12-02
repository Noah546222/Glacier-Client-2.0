#pragma once
// Pure math only. Nothing in this file touches memory, packets, or the game process, so every
// function here is checkable on its own, off-device, with plain unit tests.
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace gm {

struct Vec3 {
    float x = 0, y = 0, z = 0;
    Vec3 operator+(const Vec3& o) const { return {x + o.x, y + o.y, z + o.z}; }
    Vec3 operator-(const Vec3& o) const { return {x - o.x, y - o.y, z - o.z}; }
    Vec3 operator*(float s) const { return {x * s, y * s, z * s}; }
    float dot(const Vec3& o) const { return x * o.x + y * o.y + z * o.z; }
    float lengthSq() const { return dot(*this); }
    float length() const { return std::sqrt(lengthSq()); }
    Vec3 normalized() const { float l = length(); return l > 1e-6f ? Vec3{x / l, y / l, z / l} : Vec3{}; }
};

// A 4x4 matrix in row-major order, v' = M * v (v as a column). This is the convention most
// Bedrock-derived renderers use for the combined view-projection matrix; CONFIRM on the real
// build by dumping it and checking row 3 carries the perspective divide terms, not column 3.
struct Mat4 {
    float m[16] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};
    float& at(int r, int c) { return m[r * 4 + c]; }
    float at(int r, int c) const { return m[r * 4 + c]; }
};

struct Vec4 {
    float x = 0, y = 0, z = 0, w = 1;
};

inline Vec4 transform(const Mat4& m, const Vec3& v) {
    Vec4 out;
    out.x = m.at(0,0)*v.x + m.at(0,1)*v.y + m.at(0,2)*v.z + m.at(0,3);
    out.y = m.at(1,0)*v.x + m.at(1,1)*v.y + m.at(1,2)*v.z + m.at(1,3);
    out.z = m.at(2,0)*v.x + m.at(2,1)*v.y + m.at(2,2)*v.z + m.at(2,3);
    out.w = m.at(3,0)*v.x + m.at(3,1)*v.y + m.at(3,2)*v.z + m.at(3,3);
    return out;
}

struct ScreenPoint {
    bool onScreen;   // false if behind the camera or outside the viewport
    float x, y;      // pixels, origin top-left
};

// World -> screen using a combined view-projection matrix and the current viewport size.
// behindCameraEpsilon guards the w<=0 case (point behind the near plane).
inline ScreenPoint worldToScreen(const Mat4& viewProj, const Vec3& world, float viewportW, float viewportH) {
    Vec4 clip = transform(viewProj, world);
    if (clip.w <= 1e-4f) return {false, 0, 0};
    float ndcX = clip.x / clip.w;
    float ndcY = clip.y / clip.w;
    float sx = (ndcX * 0.5f + 0.5f) * viewportW;
    float sy = (1.0f - (ndcY * 0.5f + 0.5f)) * viewportH;  // flip: NDC +Y is up, screen +Y is down
    bool onScreen = sx >= 0 && sx <= viewportW && sy >= 0 && sy <= viewportH;
    return {onScreen, sx, sy};
}

struct AABB {
    Vec3 min, max;
    static AABB fromFeet(const Vec3& feet, float width, float height, float expand) {
        float hw = width * 0.5f + expand;
        return AABB{{feet.x - hw, feet.y - expand, feet.z - hw}, {feet.x + hw, feet.y + height + expand, feet.z + hw}};
    }
    Vec3 center() const { return (min + max) * 0.5f; }
};

inline float distancePointToAABB(const Vec3& p, const AABB& b) {
    float dx = std::max({b.min.x - p.x, 0.0f, p.x - b.max.x});
    float dy = std::max({b.min.y - p.y, 0.0f, p.y - b.max.y});
    float dz = std::max({b.min.z - p.z, 0.0f, p.z - b.max.z});
    return std::sqrt(dx*dx + dy*dy + dz*dz);
}

// Slab method ray-vs-AABB. Returns the entry distance along dir (dir need not be normalized,
// but the returned distance is then in units of dir's length, so callers should normalize dir
// first if they want a real-world distance back).
inline bool rayIntersectsAABB(const Vec3& origin, const Vec3& dir, const AABB& box, float& outDist) {
    float tMin = 0.0f, tMax = 1e9f;
    const float o[3] = {origin.x, origin.y, origin.z};
    const float d[3] = {dir.x, dir.y, dir.z};
    const float lo[3] = {box.min.x, box.min.y, box.min.z};
    const float hi[3] = {box.max.x, box.max.y, box.max.z};
    for (int i = 0; i < 3; ++i) {
        if (std::fabs(d[i]) < 1e-6f) {
            if (o[i] < lo[i] || o[i] > hi[i]) return false;
        } else {
            float t1 = (lo[i] - o[i]) / d[i];
            float t2 = (hi[i] - o[i]) / d[i];
            if (t1 > t2) std::swap(t1, t2);
            tMin = std::max(tMin, t1);
            tMax = std::min(tMax, t2);
            if (tMin > tMax) return false;
        }
    }
    outDist = tMin;
    return true;
}

// Bedrock convention assumed: yaw 0 looks toward +Z, yaw increases clockwise when viewed from
// above, pitch is degrees with positive pitch looking down. CONFIRM against a known in-game
// direction before trusting ESP/aim math built on this.
inline Vec3 lookDirection(float yawDeg, float pitchDeg) {
    float yaw = yawDeg * (float)M_PI / 180.0f;
    float pitch = pitchDeg * (float)M_PI / 180.0f;
    return Vec3{-std::sin(yaw) * std::cos(pitch), -std::sin(pitch), std::cos(yaw) * std::cos(pitch)};
}

inline float angleDifferenceDeg(float a, float b) {
    float d = std::fmod(a - b + 540.0f, 360.0f) - 180.0f;
    return d;
}

inline float lerp(float a, float b, float t) { return a + (b - a) * t; }

// One step of a circle-strafe around `pivot`: returns a horizontal unit velocity direction.
// `clockwise` picks the orbit direction; `inwardPull` in [-1,1] blends in/out of `radius`.
inline Vec3 strafeDirection(const Vec3& selfPos, const Vec3& pivot, float radius, bool clockwise, float inwardPull) {
    Vec3 toSelf = Vec3{selfPos.x - pivot.x, 0, selfPos.z - pivot.z};
    float dist = toSelf.length();
    if (dist < 1e-4f) return Vec3{1, 0, 0};
    Vec3 radial = toSelf * (1.0f / dist);                 // points away from pivot
    Vec3 tangent = clockwise ? Vec3{-radial.z, 0, radial.x} : Vec3{radial.z, 0, -radial.x};
    float pull = std::clamp((radius - dist) / std::max(radius, 0.01f), -1.0f, 1.0f) * inwardPull;
    Vec3 dir = tangent + radial * (-pull);
    return dir.normalized();
}

// A fixed-rate click/attack gate: call shouldFire(nowMs) each loop, and markFired(nowMs) once
// an attack is actually sent, so true CPS tracks fired attacks, not loop iterations.
class RateGate {
public:
    explicit RateGate(float perSecond) { setRate(perSecond); }
    void setRate(float perSecond) { intervalMs = perSecond > 0.01f ? 1000.0 / perSecond : 1e9; }
    bool ready(double nowMs) const { return nowMs - lastMs >= intervalMs; }
    void fire(double nowMs) { lastMs = nowMs; }
private:
    double intervalMs = 1000.0;
    double lastMs = -1e9;
};

}  // namespace gm

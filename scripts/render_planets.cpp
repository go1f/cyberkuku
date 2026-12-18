// Offline texture generator. Run from the repository root on macOS:
// clang++ -O3 -std=c++17 scripts/render_planets.cpp -framework CoreGraphics -framework ImageIO -framework CoreFoundation -o /tmp/planets && /tmp/planets
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>
using namespace std;

namespace {
using V = float __attribute__((ext_vector_type(3)));
struct Pixel { V color; float alpha; };
struct World {
    float roll, opening;
    V dark, mid, light, haze;
};
constexpr World worlds[] = {
    {-.37, .236, {102,34,26}, {228,121,61}, {255,237,196}, {255,169,89}},
    { .42, .316, {9,58,86}, {26,163,159}, {187,237,222}, {91,236,226}},
    { .18, .193, {128,73,34}, {227,170,82}, {255,241,200}, {255,229,155}},
    {-.58, .298, {74,31,75}, {198,87,112}, {255,210,177}, {249,148,184}}
};
float dot(V a, V b) { V p=a*b; return p.x+p.y+p.z; }
float sat(float n) { return clamp(n, 0.f, 1.f); }
float smooth(float t) { t=sat(t); return t*t*(3-2*t); }
template<typename T> T mix(T a, T b, float t) { return a+(b-a)*t; }

float hash(unsigned h) {
    h ^= h >> 16; h *= 0x7feb352d; h ^= h >> 15;
    h *= 0x846ca68b; h ^= h >> 16;
    return float(h) / 2147483648.f - 1;
}
float noise(float x, float y) {
    int i=floorf(x), j=floorf(y);
    unsigned k=unsigned(i)+unsigned(j)*16381;
    float a=smooth(x-i);
    return mix(mix(hash(k),hash(k+1),a),mix(hash(k+16381),hash(k+16382),a),smooth(y-j));
}
float fbm(float x, float y) {
    float f=0, w=.54;
    for (int i=0;i<6;++i) {
        f += w*noise(x,y);
        float a=1.81f*x+.96f*y;
        y=1.81f*y-.96f*x;
        x=a; w*=.51f;
    }
    return f;
}

// Distort latitude and longitude around alternating cyclones. Evaluate all
// bands in globe space so that their curvature increases towards the limb.
V clouds(int i, V p, float lat) {
    auto &w=worlds[i];
    float u=atan2f(p.x,p.z)+13*i, v=asinf(clamp(lat,-1.f,1.f));
    float offset=.04f*fbm(6*u,14*v);
    v+=offset;
    for (int j=0;j<4;j++) {
        float dx=u-(13*i+(.065f*i-.31f)+j*.41f);
        float dy=v-(j==0?.36f:j==1?-.17f:j==2?.49f:-.71f);
        float radius=(dx*dx+3.1f*dy*dy)*(j==0?22.f:74.f);
        if (radius>8) continue;
        float angle=(j%2?-6:8)*expf(-radius);
        u+=dx*(cosf(angle)-1)-1.76f*dy*sinf(angle);
        v+=dy*(cosf(angle)-1)+dx*.568f*sinf(angle);
    }
    float whorl=fbm(u*12,v*17);
    float speed = i==1?.145f:i==2?.025f:.06f;
    v+=speed*whorl;
    float belts=fbm(u*.9f+4,v*6+i);
    float turbulence=fbm(u*4+whorl,v*36);
    float albedo=.53f+.25f*sinf(v*(i==2?31:17)+i+2*turbulence)+belts*.6f+
        .65f*turbulence+.14f*whorl+.10f*fbm(47*u,113*v);
    if (i==1) albedo=.41f+.7f*whorl+.48f*fbm(u*3,v*5)+.3f*albedo;
    V base = albedo<.5f?mix(w.dark,w.mid,sat(albedo*2)):mix(w.mid,w.light,sat(2*albedo-1));
    return base;
}

// Optical density of a tilted debris disc with narrow gaps and a dusty inner veil.
float rings(float r) {
    if (r<1.075 || r>1.80) return 0;
    float density=.26f;
    if (r>1.24) density=.94f;
    if (r>1.53) density=.08f;
    if (r>1.582) density=.66f;
    if (r>1.707) density=.14f;
    if (r>1.72) density=.96f;
    if (r>1.75) density=.46f;
    return density*smooth((r-1.075f)*8)*smooth((1.80f-r)*22);
}

Pixel trace(int index, float x, float y, bool disc) {
    auto &w=worlds[index];
    float c=cosf(w.roll), s=sinf(w.roll);
    float a=c*x+s*y, b=c*y-s*x;
    float tilt=sqrtf(1-w.opening*w.opening);
    V axis={0,tilt,-w.opening};
    V light={-.58f*c-.762f*s,-.762f*c+.58f*s,.29f};
    float radius=x*x+y*y;
    V color={0,0,0};
    float alpha=0;
    if (radius<=1) {
        V p={a,b,sqrtf(1-radius)};
        float incidence=dot(light,p);
        float shade=sat(incidence);
        float rim=powf(1-p.z,3.f);
        V base=clouds(index,p,dot(p,axis));
        float shadow=0;
        if (disc) {
            float t=-dot(p,axis)/dot(light,axis);
            V hit=p+t*light;
            if(t>0) shadow=.61f*rings(sqrtf(dot(hit,hit)));
        }
        V reflected={.103f,.118f,.172f};
        color=V{8,9,18}+base*(reflected+powf(shade,.62f)*(1.07f-shadow));
        color+=w.haze*(.12f*expf(-8*abs(incidence))+.62f*rim)*smooth((incidence+.44f)*1.6f);
        color+=V{119,167,231}*.42f*rim;
        alpha=1;
    } else {
        float distance=sqrtf(radius)-1;
        float sun=sat((dot(V{a,b,0},light)+.72f)*.64f);
        alpha=(.64f*expf(-56*distance)+.24f*expf(-10*distance))*(.3f+.7f*sun);
        color=mix(V{100,156,244},w.haze,sun);
    }

    // The near half of the ring crosses the sphere. Rays from each ring
    // sample towards the sun test the planet for a soft shadow.
    if (disc && (radius>1 || b>0)) {
        V hit={a,b,tilt*b/w.opening};
        float r=sqrtf(dot(hit,hit));
        float coverage=rings(r);
        if (coverage>0) {
            float l=dot(hit,light);
            float shadow=l<0?smooth((1.05f-r*r+l*l)*9):0;
            float striae=.28f*noise(190*r,0)+.2f*noise(470*r,0)+.1f*sinf(140*r);
            coverage*=sat(.90f+striae);
            V rock=mix(w.haze,w.light,.66f+striae)*(.99f+striae)-V{2,8,6};
            rock=mix(rock,V{28,22,33},shadow*.90f);
            float under=alpha*(1-coverage);
            alpha=coverage+under;
            color=(color*under+rock*coverage)/alpha;
        }
    }
    return {color,alpha};
}

bool render(int index, bool disc) {
    int side=disc?480:320;
    vector<unsigned char> rgba(side*side*4);
    constexpr int samples=3;
    for(int y=0; y<side; y++) for(int x=0; x<side; x++) {
        V colors={0,0,0};
        float total=0;
        for(int j=0;j<samples;j++) for(int i=0;i<samples;i++) {
            auto p=trace(index,(x-side/2+(i+.5f)/samples)/128.f,(y-side/2+(j+.5f)/samples)/128.f,disc);
            colors+=p.color*p.alpha;
            total+=p.alpha;
        }
        auto out=rgba.data()+(x+side*y)*4;
        if (total>0) {
            for (int k=0;k<3;k++) out[k]=roundf(clamp(colors[k]/total,0.f,255.f));
            out[3]=roundf(255.f*total/(samples*samples));
        }
    }
    auto data=CGDataProviderCreateWithData(nullptr,rgba.data(),rgba.size(),nullptr);
    auto rgb=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto image=CGImageCreate(side,side,8,32,side*4,rgb,kCGImageAlphaLast,data,nullptr,false,kCGRenderingIntentDefault);
    char path[80];
    int n=snprintf(path,sizeof(path),"App/Planets/%d%s.png",index,disc?"r":"");
    auto file=CFURLCreateFromFileSystemRepresentation(nullptr,(UInt8*)path,n,false);
    auto dest=CGImageDestinationCreateWithURL(file,CFSTR("public.png"),1,nullptr);
    CGImageDestinationAddImage(dest,image,nullptr);
    bool ok=CGImageDestinationFinalize(dest);
    CFRelease(dest); CFRelease(file); CGImageRelease(image);
    CGColorSpaceRelease(rgb); CGDataProviderRelease(data);
    return ok;
}
}
int main() {
    for(int i=0;i<4;i++)
        if (!render(i,false)||!render(i,true)) return 1;
}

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
    {-.32, .28, {140,105,172}, {255,155,131}, {255,227,159}, {255,192,184}},
    { .38, .33, {68,117,170}, {92,211,203}, {217,254,208}, {168,240,242}},
    { .19, .21, {200,123,135}, {255,184,104}, {255,240,167}, {255,225,171}},
    {-.52, .27, {103,97,181}, {193,146,233}, {255,208,212}, {241,173,242}}
};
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

float bloom(float distance, float width) {
    float v = distance/width;
    return expf(-v*v);
}

// Pastel washes on a translucent disc. Vary the density of the edge
// and scatter small pools of light through the pigment.
Pixel trace(int index, float x, float y, bool disc) {
    auto &w=worlds[index];
    float c=cosf(w.roll), s=sinf(w.roll);
    float a=c*x+s*y, b=c*y-s*x;
    float radius=hypotf(x,y);
    float mist=fbm(a*1.2f+index*17,b*2.0f+7);
    float wash=fbm(a*2.7f+12,b*3.1f+mist+index*19);
    float d=radius-.92f+.046f*mist+.018f*wash;
    float light=.52f-.31f*y-.29f*x+.1f*mist+.078f*wash;
    V pigment=mix(w.dark,w.mid,smooth(light*1.64f));
    pigment=mix(pigment,w.light,smooth((light-.46f)*1.85f));
    const V white={255,250,233};
    float shine=bloom(hypotf(x+.51f,y+.48f),.64f);
    float rim=bloom(d+.07f,.09f+.13f*sat(light))*smooth(light+.13f);
    float caustic=bloom(hypotf(x-.14f,y-.72f),.56f);
    V color=mix(pigment,white,sat(.67f*shine+.46f*rim+.14f*caustic));
    color+=V{4,18,33}*caustic;
    color=mix(color,w.haze,smooth(3.4f*d+.26f));
    float alpha=.96f*smooth(.51f-d*2.45f)+.24f*bloom(d-.13f,.23f);
    alpha*=smooth((1.25f-radius)*6.3f);
    auto add=[&](float amount,V lightColor){
        float under=alpha*(1-amount);
        alpha=amount+under;
        if(alpha>0) color=(color*under+lightColor*amount)/alpha;
    };
    if(disc){
        // One luminous thread, discontinuous behind the far limb.
        float r=hypotf(a,b/w.opening);
        float dist=(r-1.58f)*w.opening/sqrtf(1-.92f*sat(a*a/2.5f));
        float visible=(b>0?1:smooth((radius-.76f)*2.9f))*smooth((1.82f-radius)*5);
        float gleam=.63f+.29f*sinf(4*a+2*b);
        add(visible*gleam*(.48f*bloom(dist,.095f)+.50f*bloom(dist,.021f)),white);
        add(visible*.17f*bloom(dist-.028f,.21f),w.haze);
    }
    const float stars[][3]={{-.48f,-.54f,.16f},{.54f,.18f,.064f},{.08f,.57f,.035f},
                             {-1.09f,.64f,.081f},{.91f,-.74f,.09f},{.83f,-.56f,.03f}};
    for(int i=0;i<(disc?6:2);i++){
        float dx=x-stars[i][0], dy=y-stars[i][1], size=stars[i][2];
        float glow=bloom(hypotf(dx,dy),size*1.15f);
        float rays=bloom(dx,size*.11f)*bloom(dy,size)+bloom(dy,size*.11f)*bloom(dx,size*.83f);
        add(sat(.48f*glow+rays),V{255,255,253});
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

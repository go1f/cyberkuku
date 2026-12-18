// Bake the translucent dust lane once. Run from the repository root:
// clang++ -std=c++17 -O3 scripts/render_nebula.cpp -framework CoreGraphics -framework ImageIO -framework CoreFoundation -o /tmp/nebula && /tmp/nebula
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>
using std::clamp;
namespace {
constexpr int scale = 3, W = 590 * scale, H = 540 * scale;
struct RGB {
    double r,g,b;
    RGB operator*(double s) const { return {r*s,g*s,b*s}; }
    RGB operator+(RGB p) const { return {r+p.r,g+p.g,b+p.b}; }
};
double smooth(double t) { t=clamp(t,0.,1.); return t*t*(3-2*t); }
double bell(double x) { return exp(-x*x); }
double hash(int x,int y) {
    uint32_t n = uint32_t(x)*0x8da6b343U ^ uint32_t(y)*0xd8163841U;
    n=(n^(n>>16))*0x7feb352dU;
    n=(n^(n>>15))*0x846ca68bU;
    return double(n^(n>>16))/4294967296.;
}
double noise(double x,double y) {
    int u=floor(x), v=floor(y);
    double a=smooth(x-u), b=smooth(y-v);
    return ((1-a)*hash(u,v)+a*hash(u+1,v))*(1-b) + ((1-a)*hash(u,v+1)+a*hash(u+1,v+1))*b;
}
double clouds(double x,double y) {
    double v=0, gain=.5;
    for(int i=0;i<7;i++) {
        v+=gain*(noise(x,y)-.5);
        double nx=1.64*x-1.23*y+13;
        y=1.23*x+1.64*y+5; x=nx; gain*=.56;
    }
    return v;
}
RGB blend(RGB a,RGB b,double t){ return a*(1-t)+b*t; }
struct Pixel {
    RGB rgb{};
    double alpha=0;
    void over(RGB color,double a) {
        rgb=blend(rgb,color,a);
        alpha+=a*(1-alpha);
    }
};
std::vector<Pixel> sky(W*H);
void dust(double x,double y,Pixel &p) {
    // The envelope follows a projected ellipse, with filaments stretched along the tangent.
    double u=(464.2-x)/394.8, v=(y-270)/238.;
    double d=(hypot(u,v)-1)*285., s=atan2(v,u)*300;
    if(std::abs(d)>163) return;
    double t=s/116, r=d/57;
    double curl=clouds(t,r), warp=clouds(t+18,r*1.28+curl*2);
    double density=clouds(t*2+warp,r*2.6+curl*2.5);
    double detail=clouds(t*3+curl*1.3,r*5+warp*3);
    double f=d+curl*99+warp*34+detail*10;
    double depth=bell(f/38)*(.58+1.1*density)+.35*bell(d/68);
    double filament=bell((f-12+detail*18)/7)+.48*bell((f+10)/2.5);
    double illumination=smooth(.42+1.65*detail+1.9*density+.35*filament);
    double mask=smooth(x/66)*smooth((590-x)/104)*smooth(y/39)*smooth((540-y)/39);
    double haze=mask*smooth((156-std::abs(d))/78)*clamp(depth,.0,1.);
    RGB cold=blend({32,46,87},{27,97,107},smooth(.52+.65*sin(s*.017)+warp));
    RGB gold=blend({215,129,123},{255,201,136},smooth(.34+.9*curl+.44*sin(s*.04)));
    RGB warm=blend({102,174,183},gold,smooth(.65+.51*cos((s+59)*.013)+1.4*density));
    RGB illuminated=blend(warm,{255,244,213},smooth(illumination*1.18+filament*.35-.32));
    RGB base=blend(cold,illuminated,smooth(illumination+.16*filament-.13));
    p.over(base,haze*clamp(.31+.24*depth+.1*filament,.0,.64));
    // Small high frequency star clusters, with a dust-free gap off the limb.
    double fleck=hash(int(x*scale),int(y*scale));
    if(fleck>.994) p.over({255,251,225},haze*(fleck-.994)*125);
}
void stars() {
    for(int i=1;i<=2200;i++) {
        double a=(hash(i,5)-.5)*3.72;
        double width=(i%3 ? 38 : 95)*(1+.32*cos(a*12));
        double shift=width*(hash(i,1)+hash(i,3)+hash(i,6)-1.5);
        double x=464.2-(394.8+shift)*cos(a), y=270+(238+shift*.64)*sin(a);
        double fade=smooth(x/50)*smooth((590-x)/95)*smooth(y/34)*smooth((540-y)/34);
        if(fade<.01) continue;
        double power=pow(hash(i,41),8), radius=.21+power*.83;
        bool bright=i%173==0;
        double span=bright?14:radius*6;
        RGB color=blend({167,225,253},{255,211,158},hash(i,85));
        for(int py=std::max(0,int((y-span)*scale));py<std::min(H,int((y+span)*scale));py++)
          for(int px=std::max(0,int((x-span)*scale));px<std::min(W,int((x+span)*scale));px++) {
            double dx=(px+.5)/scale-x,dy=(py+.5)/scale-y,dist=hypot(dx,dy);
            auto &p=sky[py*W+px];
            double strength=fade*(.4+power*.56);
            p.over(color,strength*.27*bell(dist/(3*radius)));
            if(bright){
                p.over(color,.45*fade*bell(dist/5));
                p.over({255,252,229},fade*.93*(bell(dx/.39)+bell(dy/.35))*.5*bell(dist/6));
            }
            p.over({255,253,235},(bright?fade:strength)*bell(dist/radius));
          }
    }
}
}
int main(){
    for(int y=0;y<H;++y) for(int x=0;x<W;++x)
        dust((x+.5)/scale,(y+.5)/scale,sky[y*W+x]);
    stars();
    std::vector<uint8_t> bytes; bytes.reserve(W*H*4);
    for(auto p:sky){
        for(double v:{p.rgb.r,p.rgb.g,p.rgb.b,p.alpha*255}) bytes.push_back(round(clamp(v,0.,255.)));
    }
    auto space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto data=CGDataProviderCreateWithData(nullptr,bytes.data(),bytes.size(),nullptr);
    auto image=CGImageCreate(W,H,8,32,W*4,space,kCGImageAlphaPremultipliedLast,data,nullptr,false,kCGRenderingIntentDefault);
    auto url=CFURLCreateWithFileSystemPath(nullptr,CFSTR("App/Planets/Nebula.png"),kCFURLPOSIXPathStyle,false);
    auto dest=CGImageDestinationCreateWithURL(url,CFSTR("public.png"),1,nullptr);
    if(!dest||!image) return 1;
    CGImageDestinationAddImage(dest,image,nullptr);
    return !CGImageDestinationFinalize(dest);
}

// Compile and call the real seven plugin handlers. CPU Process is the oracle;
// the GPU fixture executes production MSL math through the active backend.
#include "tjsCommHead.h"
#include "TVPTrans.h"
#include "LayerTransition.h"
#include "TVPCompositor.h"
#include "cpu_types.h"
#include "mosaic.h"
#include "wave.h"
#include "ripple.h"
#include "turn.h"
#include "rotatetrans.h"
#include "scanline.h"
#include "rgbfade.h"
#include "zoomfade.h"
#include "imagewipe.h"
#include "blurfade.h"
#include "spin.h"
#include "multiripple.h"
#include "book.h"
#include <cstdlib>
#include <algorithm>
#include <cstring>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
std::map<ttstr, iTVPTransHandlerProvider *> providers;
void Check(bool value, const char *message) {
    if(!value) throw std::runtime_error(message);
}
class Options : public iTVPSimpleOptionProvider {
public:
    std::map<ttstr, tTJSVariant> values;
    std::map<ttstr, ttstr> strings;
    tjs_error AddRef() override { return TJS_S_OK; }
    tjs_error Release() override { return TJS_S_OK; }
    tjs_error Reserved2() override { return TJS_E_NOTIMPL; }
    tjs_error GetDispatchObject(iTJSDispatch2 **out) override { *out=nullptr; return TJS_E_NOTIMPL; }
    tjs_error GetAsNumber(const tjs_char *, tjs_int64 *) override { return TJS_E_NOTIMPL; }
    tjs_error GetAsString(const tjs_char *name, const tjs_char **out) override {
        const auto it=strings.find(ttstr(name));
        if(it==strings.end()) return TJS_E_NOTIMPL;
        *out=it->second.c_str(); return TJS_S_OK;
    }
    tjs_error GetValue(const tjs_char *name, tTJSVariant *out) override {
        const auto it=values.find(ttstr(name));
        if(it==values.end()) { out->Clear(); return TJS_S_OK; }
        *out=it->second; return TJS_S_OK;
    }
    void Int(const char *name, int value) { values[ttstr(name)]=tTJSVariant(value); }
    void Real(const char *name, double value) { values[ttstr(name)]=tTJSVariant(value); }
};
class ScanLines : public iTVPScanLineProvider {
public:
    int width,height,reads=0,writes=0;
    std::vector<uint32_t> pixels;
    iTVPTexture2D *texture=nullptr;
    ScanLines(int w,int h,bool gpu,int seed) : width(w),height(h),pixels(size_t(w)*h) {
        uint32_t random=0x78421013u+seed;
        constexpr uint32_t alphas[]={0,1,63,127,128,191,254,255};
        for(size_t i=0;i<pixels.size();++i) {
            random=random*1664525u+1013904223u;
            pixels[i]=(random&0xffffffu)|(alphas[(i+seed)&7]<<24);
        }
        if(gpu) {
            texture=TVPGetRenderManager()->CreateTexture2D(nullptr,0,w,h,TVPTextureFormat::RGBA);
            texture->Update(pixels.data(),TVPTextureFormat::RGBA,w*4,tTVPRect(0,0,w,h));
        }
    }
    ~ScanLines() { if(texture) texture->Release(); }
    tjs_error AddRef() override { return TJS_S_OK; }
    tjs_error Release() override { return TJS_S_OK; }
    tjs_error GetWidth(int *out) override { *out=width; return TJS_S_OK; }
    tjs_error GetHeight(int *out) override { *out=height; return TJS_S_OK; }
    tjs_error GetPixelFormat(int *out) override { *out=32; return TJS_S_OK; }
    tjs_error GetPitchBytes(int *out) override { *out=width*4; return TJS_S_OK; }
    tjs_error GetScanLine(int line,const void **out) override {
        ++reads; Check(line>=0 && line<height,"handler read row out of bounds");
        *out=texture ? texture->GetScanLineForRead(line) : pixels.data()+size_t(line)*width;
        return TJS_S_OK;
    }
    tjs_error GetScanLineForWrite(int line,void **out) override {
        ++writes; Check(line>=0 && line<height,"handler wrote row out of bounds");
        *out=texture ? texture->GetScanLineForWrite(line) : pixels.data()+size_t(line)*width;
        return TJS_S_OK;
    }
    iTVPTexture2D *GetTexture() override { return texture; }
    iTVPTexture2D *GetTextureForRender() override { return texture; }
};
class COWScanLines : public ScanLines {
    bool detached=false;
public:
    using ScanLines::ScanLines;
    iTVPTexture2D *GetTextureForRender() override {
        if(texture && !detached) {
            auto *replacement=TVPGetRenderManager()->CreateTexture2D(width,height,texture);
            texture->Release(); texture=replacement; detached=true;
        }
        return texture;
    }
};
// Two providers can expose the same mutable bitmap; COW through one provider
// then changes the current texture observed through the other provider.
class ScanLineAlias : public iTVPScanLineProvider {
    ScanLines &owner;
public:
    explicit ScanLineAlias(ScanLines &value) : owner(value) {}
    tjs_error AddRef() override { return TJS_S_OK; }
    tjs_error Release() override { return TJS_S_OK; }
    tjs_error GetWidth(int *out) override { return owner.GetWidth(out); }
    tjs_error GetHeight(int *out) override { return owner.GetHeight(out); }
    tjs_error GetPixelFormat(int *out) override { return owner.GetPixelFormat(out); }
    tjs_error GetPitchBytes(int *out) override { return owner.GetPitchBytes(out); }
    tjs_error GetScanLine(int row,const void **out) override { return owner.GetScanLine(row,out); }
    tjs_error GetScanLineForWrite(int row,void **out) override { return owner.GetScanLineForWrite(row,out); }
    iTVPTexture2D *GetTexture() override { return owner.GetTexture(); }
    iTVPTexture2D *GetTextureForRender() override { return owner.GetTextureForRender(); }
};
struct Registration {
    Registration() {
        RegisterMosaicTransHandlerProvider(); RegisterWaveTransHandlerProvider();
        RegisterRippleTransHandlerProvider(); RegisterTurnTransHandlerProvider();
        RegisterRotateTransHandlerProvider();
        RegisterScanLineTransHandlerProvider(); RegisterRGBFadeTransHandlerProvider();
        RegisterZoomFadeTransHandlerProvider(); RegisterImageWipeTransHandlerProvider();
        RegisterBlurFadeTransHandlerProvider();
        RegisterSpinFadeTransHandlerProvider(); RegisterMultiRippleTransHandlerProvider();
        RegisterBookTransHandlerProvider();
    }
    ~Registration() {
        UnregisterBookTransHandlerProvider();
        UnregisterMultiRippleTransHandlerProvider(); UnregisterSpinFadeTransHandlerProvider();
        UnregisterBlurFadeTransHandlerProvider(); UnregisterImageWipeTransHandlerProvider();
        UnregisterZoomFadeTransHandlerProvider(); UnregisterRGBFadeTransHandlerProvider();
        UnregisterScanLineTransHandlerProvider();
        UnregisterRotateTransHandlerProvider(); UnregisterTurnTransHandlerProvider();
        UnregisterRippleTransHandlerProvider(); UnregisterWaveTransHandlerProvider();
        UnregisterMosaicTransHandlerProvider();
    }
};
void Compare(const ScanLines &cpu,ScanLines &gpu,const char *handler,int tick,int partition) {
    for(int y=0;y<cpu.height;++y) {
        auto *actual=static_cast<const uint32_t *>(gpu.texture->GetScanLineForRead(y));
        for(int x=0;x<cpu.width;++x) if(cpu.pixels[size_t(y)*cpu.width+x]!=actual[x]) {
            std::cerr<<"extrans mismatch handler="<<handler<<" tick="<<tick
                     <<" partition="<<partition<<" x="<<x<<" y="<<y
                     <<" expected="<<cpu.pixels[size_t(y)*cpu.width+x]<<" actual="<<actual[x]<<'\n';
            throw std::runtime_error("real extrans CPU / production shader parity");
        }
    }
}
}


namespace {
// Rule images for imagewipe. Row r keeps full-alpha pixels only up to a
// row-dependent column, and every fifth row has none (default edge = width/2).
class RuleImages : public iTVPSimpleImageProvider {
public:
    int width=0,height=0;
    std::vector<std::unique_ptr<ScanLines>> made;
    tjs_error LoadImage(const tjs_char *,tjs_int,tjs_uint32,tjs_uint,tjs_uint,iTVPScanLineProvider **out) override {
        made.emplace_back(new ScanLines(width,height,false,5));
        auto &rule=*made.back();
        for(int y=0;y<height;++y) for(int x=0;x<width;++x) {
            auto &px=rule.pixels[size_t(y)*width+x];
            const int edge=(y*7+3)%width;
            if(y%5==4 || x>edge) px=(px&0x00ffffffu)|(uint32_t((px>>24)%0xf1u)<<24);
        }
        *out=&rule; return TJS_S_OK;
    }
};
struct NaganoVariant {
    const char *label; std::function<void(Options &,int,int)> setup;
    int ruleW=0,ruleH=0; bool blur=false;
};
void NaganoParity(const char *name,const std::vector<NaganoVariant> &variants,uint64_t &cases) {
    const bool imagewipe=std::strcmp(name,"imagewipe")==0;
    for(int shape=0;shape<3;++shape) for(size_t v=0;v<variants.size();++v) {
        const auto &variant=variants[v];
        const int w=shape==0 ? 128 : shape==1 ? 135 : 17,h=shape==0 ? 96 : shape==1 ? 99 : 13;
        const int sourceW=w+64,sourceH=h+64,outputW=w+7,outputH=h+9;
        Options options; options.Int("time",1000);
        variant.setup(options,w,h);
        RuleImages rules;
        if(imagewipe) {
            rules.width=variant.ruleW ? std::max(1,variant.ruleW*w/128) : w; rules.height=variant.ruleH ? std::max(1,h+variant.ruleH) : h;
            options.strings[ttstr("rule")]=ttstr("rule.png"); options.values[ttstr("rule")]=tTJSVariant(ttstr("rule.png"));
        }
        iTVPBaseTransHandler *base=nullptr;
        std::srand(1234u+unsigned(shape)); // multiripple draws its centres from rand() in the constructor
        Check(TJS_SUCCEEDED(providers.at(ttstr(name))->StartTransition(&options,&rules,ltOpaque,w,h,w,h,nullptr,nullptr,&base)),
              "extNagano provider construction failed");
        auto *handler=static_cast<iTVPDivisibleTransHandler *>(base);
        ScanLines source1(sourceW,sourceH,false,3),source2(sourceW,sourceH,false,11);
        ScanLines gpuSource1(sourceW,sourceH,true,3),gpuSource2(sourceW,sourceH,true,11);
        std::vector<int> ticks;
        for(int tick=0;tick<=1000;tick+=37) ticks.push_back(tick);
        for(int tick:{1,2,500,999,1000,1300}) ticks.push_back(tick);
        std::sort(ticks.begin(),ticks.end());
        // StartProcess is monotonic in time only through its first call; the
        // unsorted extra ticks above are folded in order.
        for(int tick:ticks) {
            Check(handler->StartProcess(100+tick)==TJS_S_TRUE,"StartProcess lifecycle changed");
            for(int partition=0;partition<3;++partition) {
                ScanLines expected(outputW,outputH,false,19),actual(outputW,outputH,true,19);
                const int reads1=gpuSource1.reads,reads2=gpuSource2.reads;
                std::vector<tTVPRect> rects;
                if(partition==0) rects.emplace_back(0,0,w,h);
                else if(partition==1) {
                    for(int y=h;y>0;) { int top=std::max(0,y-7); rects.emplace_back(0,top,w,y); y=top; }
                } else { rects.emplace_back(std::min(5,w-1),std::min(7,h-1),w-1,h-1); rects.emplace_back(1,2,2,3); }
                for(const auto &r:rects) {
                    tTVPDivisibleData data{};
                    data.Left=r.left; data.Top=r.top; data.Width=r.right-r.left; data.Height=r.bottom-r.top;
                    data.DestLeft=r.left+3; data.DestTop=r.top+4;
                    data.Dest=&expected; data.Src1=&source1; data.Src2=&source2;
                    const bool sameSource=tick==500 && partition==2;
                    if(sameSource) data.Src2=&source1;
                    Check(TJS_SUCCEEDED(handler->Process(&data)),"CPU handler Process failed");
                    data.Dest=&actual; data.Src1=&gpuSource1; data.Src2=&gpuSource2;
                    if(sameSource) data.Src2=&gpuSource1;
                    Check(TJS_SUCCEEDED(handler->Process(&data)),"GPU handler Process failed");
                }
                // Blur frames of blurfade must stay on the CPU; every other
                // supported case must not open a single CPU scanline.
                const bool mustCPU=variant.blur && tick==500;
                const bool mustGPU=!variant.blur || tick==0 || tick>=1000;
                const int newReads1=gpuSource1.reads-reads1,newReads2=gpuSource2.reads-reads2;
                if(mustGPU && (actual.writes || newReads1 || newReads2))
                    std::cerr<<"extNagano residency failed handler="<<name<<" variant="<<variant.label<<" shape="<<shape
                             <<" tick="<<tick<<" partition="<<partition<<" writes="<<actual.writes
                             <<" reads1="<<newReads1<<" reads2="<<newReads2<<'\n';
                Check(!mustGPU || (actual.writes==0 && newReads1==0 && newReads2==0),
                      "resident extNagano handler opened a CPU scanline");
                Check(!mustCPU || actual.writes>0,"blurred frame did not use the CPU blur");
                Compare(expected,actual,name,tick,partition); ++cases;
            }
            if(tick<=900) Check(handler->EndProcess()==TJS_S_TRUE,"EndProcess lifecycle changed");
            if(tick>=1000) Check(handler->EndProcess()==TJS_S_FALSE,"EndProcess lifecycle changed");
        }
        iTVPScanLineProvider *final=nullptr;
        Check(TJS_SUCCEEDED(handler->MakeFinalImage(&final,&source1,&source2)) && final==&source2,
              "final transition image changed");
        if(v==0 && shape<2) {
            // Real destination/source alias is sequential on the CPU: it must
            // be rejected before any GPU write and match the CPU result.
            handler->StartProcess(600);
            ScanLines expected(outputW,outputH,false,19),actual(outputW,outputH,true,19);
            tTVPDivisibleData data{};
            data.Left=5; data.Top=7; data.Width=w-9; data.Height=h-12;
            data.DestLeft=8; data.DestTop=11;
            data.Dest=&expected; data.Src1=&expected; data.Src2=&source2;
            Check(TJS_SUCCEEDED(handler->Process(&data)),"alias CPU Process failed");
            data.Dest=&actual; data.Src1=&actual; data.Src2=&gpuSource2;
            Check(TJS_SUCCEEDED(handler->Process(&data)),"alias fallback Process failed");
            Check(actual.writes>0,"actual texture alias did not fall back before encoding");
            Compare(expected,actual,name,600,3); ++cases;
        }
        handler->Release();
    }
}
// multiripple takes its centres from rand() in the constructor only. Seeded
// identically, a CPU-only run and a GPU run must leave rand() in the same state
// and produce the same pixels.
void MultiRippleRandTests(uint64_t &cases) {
    for(int count:{1,2,6,20}) {
        const int w=135,h=99;
        uint32_t after[2]; std::vector<uint32_t> result[2];
        for(int gpu=0;gpu<2;++gpu) {
            Options options; options.Int("time",1000); options.Int("count",count);
            iTVPBaseTransHandler *base=nullptr;
            std::srand(77u+unsigned(count));
            Check(TJS_SUCCEEDED(providers.at(ttstr("multiripple"))->StartTransition(&options,nullptr,ltOpaque,w,h,w,h,nullptr,nullptr,&base)),
                  "multiripple construction failed");
            auto *handler=static_cast<iTVPDivisibleTransHandler *>(base);
            ScanLines source1(w,h,gpu!=0,3),source2(w,h,gpu!=0,11),dest(w,h,gpu!=0,19);
            for(int tick:{0,300,700,1000}) {
                handler->StartProcess(100+tick);
                tTVPDivisibleData data{}; data.Width=w; data.Height=h;
                data.Dest=&dest; data.Src1=&source1; data.Src2=&source2;
                Check(TJS_SUCCEEDED(handler->Process(&data)),"multiripple Process failed");
            }
            Check(gpu==0 || (dest.writes==0 && source1.reads==0 && source2.reads==0),"multiripple left the GPU path");
            after[gpu]=uint32_t(std::rand());
            for(int y=0;y<h;++y) for(int x=0;x<w;++x)
                result[gpu].push_back(gpu ? static_cast<const uint32_t *>(dest.texture->GetScanLineForRead(y))[x] : dest.pixels[size_t(y)*w+x]);
            handler->Release();
        }
        Check(after[0]==after[1],"GPU multiripple changed the rand() sequence");
        Check(result[0]==result[1],"multiripple rand-seeded CPU / GPU mismatch"); ++cases;
    }
}
// book picks its page direction with one rand() call in the provider. The GPU
// path must neither add nor skip a call, and must follow the same direction.
void BookRandTests(uint64_t &cases) {
    for(unsigned seed=1;seed<=8;++seed) {
        const int w=135,h=99;
        std::srand(seed); const int expectedDir=std::rand()&1; const uint32_t expectedNext=uint32_t(std::rand());
        uint32_t after[2]; std::vector<uint32_t> result[2];
        for(int gpu=0;gpu<2;++gpu) {
            Options options; options.Int("time",1000);
            if(!gpu) options.Int("dir",expectedDir); // CPU oracle: explicit direction, no rand()
            iTVPBaseTransHandler *base=nullptr;
            std::srand(seed);
            Check(TJS_SUCCEEDED(providers.at(ttstr("book"))->StartTransition(&options,nullptr,ltOpaque,w,h,w,h,nullptr,nullptr,&base)),
                  "book construction failed");
            auto *handler=static_cast<iTVPDivisibleTransHandler *>(base);
            ScanLines source1(w,h,gpu!=0,3),source2(w,h,gpu!=0,11),dest(w,h,gpu!=0,19);
            for(int tick:{0,200,500,800,1000}) {
                handler->StartProcess(100+tick);
                tTVPDivisibleData data{}; data.Width=w; data.Height=h;
                data.Dest=&dest; data.Src1=&source1; data.Src2=&source2;
                Check(TJS_SUCCEEDED(handler->Process(&data)),"book Process failed");
                for(int y=0;y<h;++y) for(int x=0;x<w;++x)
                    result[gpu].push_back(gpu ? static_cast<const uint32_t *>(dest.texture->GetScanLineForRead(y))[x] : dest.pixels[size_t(y)*w+x]);
            }
            Check(gpu==0 || (dest.writes==0 && source1.reads==0 && source2.reads==0),"book left the GPU path");
            after[gpu]=uint32_t(std::rand());
            handler->Release();
        }
        Check(after[1]==expectedNext,"GPU book changed the rand() sequence");
        Check(result[0]==result[1],"book rand-chosen direction CPU / GPU mismatch"); ++cases;
    }
}
void NaganoHandlerTests(uint64_t &cases) {
    auto none=[](Options &,int,int) {};
    NaganoParity("scanline",{{"default",none}},cases);
    auto delays=[](int r,int g,int b,int a) { return [=](Options &o,int,int) {
        o.Int("delayR",r); o.Int("delayG",g); o.Int("delayB",b); o.Int("delayA",a); }; };
    NaganoParity("rgbfade",{{"default",none},{"mixed",delays(64,128,200,30)},{"all255",delays(255,255,255,255)},
                            {"alphaOnly",delays(0,0,0,100)},{"clamped",delays(-5,300,17,255)}},cases);
    auto zooms=[](int z1,int z2) { return [=](Options &o,int,int) { o.Int("zoom1",z1); o.Int("zoom2",z2); }; };
    NaganoParity("zoomfade",{{"default",none},{"zoomOut",zooms(150,50)},{"flat",zooms(100,100)},
                             {"strong",zooms(400,30)},{"mild",zooms(103,97)}},cases);
    auto wipe=[](int dir) { return [=](Options &o,int,int) { o.Int("dir",dir); }; };
    NaganoParity("imagewipe",{{"dir0",wipe(0)},{"dir1",wipe(1)},{"narrowRule",wipe(0),43,0},
                              {"narrowRule1",wipe(1),43,0},{"wideRule",wipe(0),160,0},{"wideRule1",wipe(1),160,0},
                              {"shortRule",wipe(0),0,-10},{"tallRule",wipe(1),0,30},{"dir2",wipe(2)}},cases);
    auto blur=[](int b1,int b2,int type,double exponent) { return [=](Options &o,int,int) {
        if(b1) o.Int("blur1x",b1); if(b1) o.Int("blur1y",b1+1); if(b2) o.Int("blur2",b2);
        o.Int("type",type); o.Real("exponent",exponent); }; };
    auto spins=[](int t1,int t2) { return [=](Options &o,int,int) { o.Int("type1",t1); o.Int("type2",t2); }; };
    NaganoParity("spin",{{"default",none},{"swapped",spins(1,0)},{"doorLeft",spins(4,5)},{"doorLeft2",spins(5,4)},
                         {"doorRight",spins(6,7)},{"doorRight2",spins(7,6)},{"staticFirst",spins(-1,0)},
                         {"staticSecond",spins(0,-1)},{"bothStatic",spins(-1,-1)},{"reserved",spins(2,9)},
                         {"mixed",spins(4,7)}},cases);
    auto ripples=[](int count,int rwidth,int wavecount,int drift,double roundness,double delay) {
        return [=](Options &o,int,int) { o.Int("count",count); o.Int("rwidth",rwidth); o.Int("wavecount",wavecount);
            o.Int("maxdrift",drift); o.Real("roundness",roundness); o.Real("delaylast",delay); }; };
    NaganoParity("multiripple",{{"default",none},{"two",ripples(2,32,2,24,1.0,1.0)},{"six",ripples(6,16,3,40,0.6,1.0)},
                                {"twenty",ripples(20,8,1,10,1.7,2.0)},{"noDrift",ripples(4,32,2,0,1.0,0.3)},
                                {"bigDrift",ripples(3,24,2,300,1.0,1.5)}},cases);
    MultiRippleRandTests(cases);
    auto pages=[](int dir) { return [=](Options &o,int,int) { o.Int("dir",dir); }; };
    NaganoParity("book",{{"random",none},{"rl",pages(0)},{"lr",pages(1)},{"other",pages(5)}},cases);
    BookRandTests(cases);
    NaganoParity("blurfade",{{"default",none},{"exp2",blur(0,0,0,2.0)},{"exp05",blur(0,0,0,0.5)},
                             {"box",blur(4,3,0,1.0),0,0,true},{"bilinear",blur(3,4,1,1.0),0,0,true},
                             {"oneSide",blur(0,4,0,1.5),0,0,true},{"tooLarge",blur(5000,-3,0,1.0)}},cases);
}
}

// The parity binary deliberately omits TVPTrans.cpp. Only provider registration
// is substituted; provider construction, time stepping, Process and tables are
// compiled from unchanged production translation units.
void TVPAddTransHandlerProvider(iTVPTransHandlerProvider *provider) {
    const tjs_char *name=nullptr; provider->GetName(&name);
    providers[ttstr(name)]=provider;
}
void TVPRemoveTransHandlerProvider(iTVPTransHandlerProvider *provider) {
    for(auto it=providers.begin();it!=providers.end();++it)
        if(it->second==provider) { providers.erase(it); return; }
}

// Apple uses the C ripple implementation. Only CPU feature detection is
// substituted, so portable tests cannot accidentally select x86 SIMD math.
tjs_uint32 TVPGetCPUType() { return 0; }

void TransitionHandlerTests(krkrsdl3::iTVPRenderBackend *) {
    Check(TVPHasMetalLayerTransitionSupport(),"test backend lacks transition compute support");
    Registration registration;
    uint64_t cases=0;
    const char *names[]={"mosaic","wave","ripple","turn","rotatezoom","rotatevanish","rotateswap"};
    for(const auto *name:names) for(int shape=0;shape<2;++shape)
    for(int variant=0;variant<(std::strcmp(name,"wave")==0 || std::strcmp(name,"mosaic")==0 ? 3 : std::strcmp(name,"ripple")==0 ? 5 : 2);++variant) {
        const int w=shape ? 135 : 128,h=shape ? 99 : 96;
        // Logical handler canvas, actual sources, and output have independent
        // sizes. Padded sources also exercise legacy turn's final block reads.
        const int sourceW=w+64,sourceH=h+64,outputW=w+7,outputH=h+9;
        Options options;
        options.Int("time",1000); options.Int("maxsize",variant==2 ? 2 : variant ? 9 : 30);
        options.Int("maxh",17); options.Real("maxomega",0.217);
        options.Int("wavetype",variant); options.Int("maxdrift",variant==4 ? std::min(w,h)-1 : 3);
        options.Int("rwidth",16<<std::min(variant,3));
        // The legacy ripple half-map assumes its center is on the larger half
        // of an odd canvas. Avoid the old out-of-table floor-center case.
        options.Int("centerx",variant&1 ? w/3 : (w+1)/2);
        options.Int("centery",variant&1 ? h/3 : (h+1)/2);
        options.Int("bgcolor",0x6478ab12); options.Int("bgcolor1",0x09123f5a);
        options.Int("bgcolor2",0x784312ed);
        options.Real("roundness",variant&1 ? 1.37 : 1.0);
        options.Real("speed",6.0); options.Real("factor",variant ? 0.42 : 0.1);
        options.Real("twist",variant ? -0.65 : 0.35);
        options.Real("accel",variant ? -2.0 : 2.0);
        options.Real("twistaccel",variant ? 0.0 : 1.5);
        auto layerType=std::strcmp(name,"wave")==0 ?
            (variant==0 ? ltOpaque : variant==1 ? ltAlpha : ltAddAlpha) : ltOpaque;
        iTVPBaseTransHandler *base=nullptr;
        auto *provider=providers.at(ttstr(name));
        Check(TJS_SUCCEEDED(provider->StartTransition(&options,nullptr,layerType,w,h,w,h,nullptr,nullptr,&base)),"provider construction failed");
        auto *handler=static_cast<iTVPDivisibleTransHandler *>(base);
        ScanLines source1(sourceW,sourceH,false,3),source2(sourceW,sourceH,false,11);
        ScanLines gpuSource1(sourceW,sourceH,true,3),gpuSource2(sourceW,sourceH,true,11);
        // Include time endpoints, timeout and jumps; turn covers every phase.
        std::vector<int> ticks={0,1,157,500,999,1000,1300};
        if(std::strcmp(name,"turn")==0) {
            ticks.clear(); for(int tick=0;tick<=1000;tick+=10) ticks.push_back(tick);
            ticks.push_back(1000); ticks.push_back(1300);
        }
        for(int tick:ticks) {
            Check(handler->StartProcess(100+tick)==TJS_S_TRUE,"StartProcess lifecycle changed");
            for(int partition=0;partition<3;++partition) {
                ScanLines expected(outputW,outputH,false,19),actual(outputW,outputH,true,19);
                std::vector<tTVPRect> rects;
                if(partition==0) rects.emplace_back(0,0,w,h);
                else if(partition==1) {
                    for(int y=h;y>0;) { int top=std::max(0,y-7); rects.emplace_back(0,top,w,y); y=top; }
                } else {
                    // Tiny and odd ROIs with nonzero source/destination origins.
                    rects.emplace_back(5,7,w-3,h-2); rects.emplace_back(1,2,2,3);
                }
                for(const auto &r:rects) {
                    tTVPDivisibleData data{};
                    data.Left=r.left; data.Top=r.top; data.Width=r.right-r.left; data.Height=r.bottom-r.top;
                    data.DestLeft=r.left+3; data.DestTop=r.top+4;
                    data.Dest=&expected; data.Src1=&source1; data.Src2=&source2;
                    const bool sameSource=tick==500 && partition==2;
                    if(sameSource) data.Src2=&source1;
                    Check(TJS_SUCCEEDED(handler->Process(&data)),"CPU handler Process failed");
                    data.Dest=&actual; data.Src1=&gpuSource1; data.Src2=&gpuSource2;
                    if(sameSource) data.Src2=&gpuSource1;
                    Check(TJS_SUCCEEDED(handler->Process(&data)),"GPU handler Process failed");
                }
                if(actual.writes || gpuSource1.reads || gpuSource2.reads)
                    std::cerr<<"extrans residency failed handler="<<name<<" shape="<<shape
                             <<" variant="<<variant<<" tick="<<tick<<" partition="<<partition<<'\n';
                Check(actual.writes==0 && gpuSource1.reads==0 && gpuSource2.reads==0,
                      "resident handler opened a CPU scanline");
                Compare(expected,actual,name,tick,partition); ++cases;
            }
            Check(handler->EndProcess()==(tick>=1000 ? TJS_S_FALSE : TJS_S_TRUE),"EndProcess lifecycle changed");
        }
        iTVPScanLineProvider *final=nullptr;
        Check(TJS_SUCCEEDED(handler->MakeFinalImage(&final,&source1,&source2)) && final==&source2,
              "final transition image changed");
        if(std::strcmp(name,"wave")==0) {
            // Actual destination/source alias preserves the CPU's sequential
            // scanline order. It must reject the resident path before writes.
            handler->StartProcess(600);
            ScanLines expected(outputW,outputH,false,19),actual(outputW,outputH,true,19);
            tTVPDivisibleData data{};
            data.Left=5; data.Top=7; data.Width=w-9; data.Height=h-12;
            data.DestLeft=8; data.DestTop=11;
            data.Dest=&expected; data.Src1=&expected; data.Src2=&source2;
            Check(TJS_SUCCEEDED(handler->Process(&data)),"alias CPU Process failed");
            data.Dest=&actual; data.Src1=&actual; data.Src2=&gpuSource2;
            Check(TJS_SUCCEEDED(handler->Process(&data)),"alias fallback Process failed");
            Check(actual.writes>0,"actual texture alias did not fall back before encoding");
            Compare(expected,actual,name,500,3); ++cases;
            COWScanLines expectedCOW(outputW,outputH,false,19),actualCOW(outputW,outputH,true,19);
            ScanLineAlias expectedAlias(expectedCOW),actualAlias(actualCOW);
            data.Dest=&expectedCOW; data.Src1=&expectedAlias; data.Src2=&source2;
            Check(TJS_SUCCEEDED(handler->Process(&data)),"CPU provider alias Process failed");
            data.Dest=&actualCOW; data.Src1=&actualAlias; data.Src2=&gpuSource2;
            Check(TJS_SUCCEEDED(handler->Process(&data)),"COW provider alias fallback Process failed");
            Check(actualCOW.writes>0,"COW changed a logical source alias into a snapshot GPU operation");
            Compare(expectedCOW,actualCOW,name,500,4); ++cases;
        }
        handler->Release();
    }
    NaganoHandlerTests(cases);
    // Unsafe ripple maxdrift=0 previously constructed an empty drift table.
    Options invalid; invalid.Int("time",1000); invalid.Int("maxdrift",0);
    iTVPBaseTransHandler *handler=nullptr; bool rejected=false;
    try { providers.at(ttstr("ripple"))->StartTransition(&invalid,nullptr,ltOpaque,128,96,128,96,nullptr,nullptr,&handler); }
    catch(const std::exception &) { rejected=true; }
    Check(rejected && !handler,"ripple maxdrift zero must be rejected before table construction");
    Options oddCenter; oddCenter.Int("time",1000); oddCenter.Int("maxdrift",3);
    rejected=false;
    try { providers.at(ttstr("ripple"))->StartTransition(&oddCenter,nullptr,ltOpaque,135,99,135,99,nullptr,nullptr,&handler); }
    catch(const std::exception &) { rejected=true; }
    Check(rejected && !handler,"ripple undefined odd floor-center must be rejected before table construction");
    // With the original unsigned HalfTime division, maxsize=1 gives a negative
    // block at tick 1 (-1752346655 on the supported 32-bit-int platforms).
    const int originalBlock=static_cast<int>((int64_t(1-2)*int64_t(1))/uint64_t(500)+2);
    Check(originalBlock<0,"mosaic maxsize=1 unsafe-domain regression assumption changed");
    Options invalidMosaic; invalidMosaic.Int("time",1000); invalidMosaic.Int("maxsize",1);
    rejected=false;
    try { providers.at(ttstr("mosaic"))->StartTransition(&invalidMosaic,nullptr,ltOpaque,128,96,128,96,nullptr,nullptr,&handler); }
    catch(const std::exception &) { rejected=true; }
    Check(rejected && !handler,"mosaic undefined maxsize=1 must be rejected before processing");
    std::cout<<"PASS real seven extrans and eight extNagano handlers: "<<cases<<" exact CPU / production shader frame-region cases\n";
}

void TransitionHandlerDispatchFailureTests(const std::function<void(bool)> &inject) {
    Registration registration;
    const char *names[]={"mosaic","wave","ripple","turn","rotatezoom","rotatevanish","rotateswap",
        "scanline","rgbfade","zoomfade","imagewipe","blurfade","spin","multiripple","book"};
    for(const auto *name:names) {
        Options options; options.Int("time",1000); options.Int("maxdrift",3);
        RuleImages rules; rules.width=128; rules.height=96;
        options.strings[ttstr("rule")]=ttstr("rule.png"); options.values[ttstr("rule")]=tTJSVariant(ttstr("rule.png"));
        iTVPBaseTransHandler *base=nullptr;
        Check(TJS_SUCCEEDED(providers.at(ttstr(name))->StartTransition(&options,&rules,ltOpaque,
            128,96,128,96,nullptr,nullptr,&base)),"fault fixture provider construction failed");
        auto *handler=static_cast<iTVPDivisibleTransHandler *>(base);
        handler->StartProcess(100); handler->StartProcess(600);
        ScanLines source1(192,160,true,3),source2(192,160,true,11),dest(135,105,true,19);
        tTVPDivisibleData data{};
        data.Left=5; data.Top=7; data.Width=80; data.Height=60;
        data.DestLeft=8; data.DestTop=11;
        data.Dest=&dest; data.Src1=&source1; data.Src2=&source2;
        inject(true);
        bool propagated=false;
        try { handler->Process(&data); }
        catch(const std::bad_alloc &) { propagated=true; }
        catch(...) { inject(false); handler->Release(); throw; }
        inject(false); handler->Release();
        if(!propagated) std::cerr<<"post-dispatch exception failed handler="<<name<<'\n';
        Check(propagated,"post-dispatch bad_alloc was swallowed by the handler");
        Check(dest.writes==0 && source1.reads==0 && source2.reads==0,
              "post-dispatch failure replayed the transition ROI on CPU");
    }
    std::cout<<"PASS all fifteen real extrans/extNagano handlers propagate post-dispatch bad_alloc without CPU replay\n";
}

void TransitionHandlerPipelineFailureTests(const std::function<void(bool)> &inject) {
    Check(TVPHasMetalLayerTransitionSupport(),"pipeline rejection must retain the support probe");
    Registration registration;
    const char *names[]={"mosaic","wave","ripple","turn","rotatezoom","rotatevanish","rotateswap",
        "scanline","rgbfade","zoomfade","imagewipe","blurfade","spin","multiripple","book"};
    for(const auto *name:names) {
        Options options; options.Int("time",1000); options.Int("maxdrift",3);
        RuleImages rules; rules.width=128; rules.height=96;
        options.strings[ttstr("rule")]=ttstr("rule.png"); options.values[ttstr("rule")]=tTJSVariant(ttstr("rule.png"));
        iTVPBaseTransHandler *base=nullptr;
        Check(TJS_SUCCEEDED(providers.at(ttstr(name))->StartTransition(&options,&rules,ltOpaque,
            128,96,128,96,nullptr,nullptr,&base)),"pipeline fixture provider construction failed");
        auto *handler=static_cast<iTVPDivisibleTransHandler *>(base);
        handler->StartProcess(100); handler->StartProcess(600);
        ScanLines source1(192,160,false,3),source2(192,160,false,11),expected(135,105,false,19);
        ScanLines gpuSource1(192,160,true,3),gpuSource2(192,160,true,11),actual(135,105,true,19);
        const auto unchanged=expected.pixels;
        tTVPDivisibleData data{};
        data.Left=5; data.Top=7; data.Width=80; data.Height=60;
        data.DestLeft=8; data.DestTop=11;
        data.Dest=&expected; data.Src1=&source1; data.Src2=&source2;
        Check(TJS_SUCCEEDED(handler->Process(&data)),"pipeline fixture CPU oracle failed");
        data.Dest=&actual; data.Src1=&gpuSource1; data.Src2=&gpuSource2;
        inject(true);
        try {
            Check(TVPHasMetalLayerTransitionSupport(),"reject flag incorrectly disabled the capability probe");
            Check(TJS_SUCCEEDED(handler->Process(&data)),"pipeline rejection did not complete through CPU fallback");
        }
        catch(...) { inject(false); handler->Release(); throw; }
        inject(false); handler->Release();
        Check(actual.writes>0 && gpuSource1.reads>0 && gpuSource2.reads>0,
              "pipeline rejection bypassed the real CPU handler scanlines");
        Compare(expected,actual,name,500,5);
        for(int y=0;y<expected.height;++y) for(int x=0;x<expected.width;++x)
            if(x<8 || x>=88 || y<11 || y>=71)
                Check(expected.pixels[size_t(y)*expected.width+x]==unchanged[size_t(y)*expected.width+x],
                      "pipeline fallback changed pixels outside the destination ROI");
    }
    std::cout<<"PASS all fifteen real extrans/extNagano handlers, pipeline rejection: exact CPU fallback and unchanged ROI exterior\n";
}

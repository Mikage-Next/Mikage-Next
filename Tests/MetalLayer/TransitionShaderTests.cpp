#include "LayerTransitionGeometry.h"
#include <algorithm>
#include <cstring>
#include <array>
#include <iostream>
#include <stdexcept>
#include "extNagano/common.h"
#include "ProductionUnivTransMath.inc"
#include "ProductionTransitionMath.inc"

extern "C" unsigned char TVPOpacityOnOpacityTable[65536];
uint32_t TVPTestTransitionPixel(const TVPLayerTransitionOperation& op,int x,int y,
        const uint8_t* s1,int pitch1,const uint8_t* s2,int pitch2) {
    const int dummyRows[26]{}; const uint16_t dummyTable[8]{};
    return transition_shader::transitionPixel(x,y,op.params,
        op.rows ? reinterpret_cast<const int*>(op.rows->data()) : dummyRows,
        op.table ? reinterpret_cast<const uint16_t*>(op.table->data()) : dummyTable,
        TVPOpacityOnOpacityTable,{s1,pitch1},{s2,pitch2});
}
void TransitionContractTests() {
    auto require=[](bool ok,const char* message) {if(!ok) throw std::runtime_error(message);};
    static_assert(int(TVPLayerTransitionKind::Mosaic)==1 && int(TVPLayerTransitionKind::RotateSwap)==7 &&
                  int(TVPLayerTransitionKind::ScanLine)==8 && int(TVPLayerTransitionKind::RGBFade)==9 &&
                  int(TVPLayerTransitionKind::ZoomFade)==10 && int(TVPLayerTransitionKind::ImageWipe)==11 &&
                  int(TVPLayerTransitionKind::BlurFade)==12 && int(TVPLayerTransitionKind::Spin)==13 &&
                  int(TVPLayerTransitionKind::MultiRipple)==14 && int(TVPLayerTransitionKind::Book)==15 &&
                  int(TVPLayerTransitionKind::Count)==16,"transition IDs");
    TVPLayerTransitionOperation op; auto& p=op.params;
    p.frameWidth=16;p.frameHeight=16;p.width=16;p.height=16;p.blockSize=2;
    for(int kind:{-1,0,16,17,2147483647}) {
        p.kind=kind;
        require(layer_transition::Validate(op,16,16,16,16,16,16)==TVPLayerTransitionResult::Unsupported,
                "invalid transition kind accepted");
    }
    p.kind=1;
    require(layer_transition::Validate(op,16,16,16,16,16,16)==TVPLayerTransitionResult::Applied,"mosaic preflight rejected");
    p.destLeft=1;
    require(layer_transition::Validate(op,16,16,16,16,16,16)==TVPLayerTransitionResult::InvalidGeometry,"target overflow accepted");
    p.destLeft=0;p.blockSize=0;
    require(layer_transition::Validate(op,16,16,16,16,16,16)==TVPLayerTransitionResult::InvalidParameters,"zero block accepted");
    p.kind=2;p.flags=0;
    require(layer_transition::Validate(op,16,16,16,16,16,16)==TVPLayerTransitionResult::InvalidParameters,"missing wave rows accepted");
    std::array<int32_t,16> shifts{};op.rows=TVPMakeTransitionBytes(shifts.data(),sizeof(shifts));
    require(layer_transition::Validate(op,16,16,16,16,16,16)==TVPLayerTransitionResult::Applied,"wave rows rejected");
    TVPLayerTransitionOperation turn;
    turn.params.kind=4;turn.params.frameWidth=128;turn.params.frameHeight=64;turn.params.width=64;turn.params.height=64;
    turn.params.left=64;turn.params.offsetX=2;turn.params.phase=INT32_MIN;
    std::vector<uint8_t> table((64*64*8+64)*4);
    turn.table=TVPMakeTransitionBytes(table.data(),table.size());
    require(layer_transition::Validate(turn,64,64,128,64,128,64)==TVPLayerTransitionResult::InvalidParameters,
        "turn phase signed overflow accepted");
    // extNagano kinds: buffer sizes and indexes are validated before any kernel read.
    {
        auto make=[](int kind,int w,int h) { TVPLayerTransitionOperation o; auto& q=o.params;
            q.kind=kind;q.frameWidth=16;q.frameHeight=12;q.left=2;q.top=1;q.width=w;q.height=h;
            q.destLeft=1;q.destTop=1;return o; };
        auto check=[&](const TVPLayerTransitionOperation& o,TVPLayerTransitionResult want,const char* message) {
            require(layer_transition::Validate(o,20,20,16,12,16,12)==want,message); };
        using R=TVPLayerTransitionResult;
        auto bytes=[](size_t ints,int32_t value=0) { std::vector<int32_t> v(ints,value);
            return TVPMakeTransitionBytes(v.data(),v.size()*4); };
        auto scan=make(8,10,6); scan.params.offsetX=16; check(scan,R::Applied,"scanline end position rejected");
        scan.params.offsetX=17; check(scan,R::InvalidParameters,"scanline position past width accepted");
        scan.params.offsetX=-1; check(scan,R::InvalidParameters,"scanline negative position accepted");
        scan.params.offsetX=3; scan.rows=bytes(1); check(scan,R::InvalidParameters,"scanline stray rows accepted");
        auto rgb=make(9,10,6); rgb.params.flags=2; check(rgb,R::Applied,"rgbfade copy mode rejected");
        rgb.params.flags=3; check(rgb,R::InvalidParameters,"rgbfade unknown mode accepted");
        auto blurfade=make(12,10,6); blurfade.params.ratio=255; check(blurfade,R::Applied,"blurfade rejected");
        blurfade.table=bytes(4); check(blurfade,R::InvalidParameters,"blurfade stray table accepted");
        auto zoom=make(10,10,6); check(zoom,R::InvalidParameters,"zoomfade missing rows accepted");
        zoom.rows=bytes(2*6+2*10,3); check(zoom,R::Applied,"zoomfade rows rejected");
        zoom.rows=bytes(2*6+2*10-1,3); check(zoom,R::InvalidParameters,"zoomfade short rows accepted");
        zoom.rows=bytes(2*6+2*10+1,3); check(zoom,R::InvalidParameters,"zoomfade long rows accepted");
        zoom.rows=bytes(2*6+2*10,12); check(zoom,R::InvalidParameters,"zoomfade row index past source height accepted");
        {   std::vector<int32_t> v(2*6+2*10,3); v[2*6+5]=16; zoom.rows=TVPMakeTransitionBytes(v.data(),v.size()*4);
            check(zoom,R::InvalidParameters,"zoomfade column index past source width accepted");
            v[2*6+5]=-1; zoom.rows=TVPMakeTransitionBytes(v.data(),v.size()*4);
            check(zoom,R::InvalidParameters,"zoomfade negative column index accepted"); }
        // Rule columns 4..8 kept, threshold 3: the band of row edge e reads rule columns [max(2,3)-3, min(12,3+e)-3).
        auto wipe=make(11,10,6); auto& w=wipe.params; w.offsetX=3;w.blockSize=9;w.mapWidth=0;w.mapHeight=9;
        auto rowsFor=[&](int edge,int cols,int mapHeight) { std::vector<int32_t> v(6+6*mapHeight,0);
            for(int n=0;n<6;++n) v[n]=edge; (void)cols; return TVPMakeTransitionBytes(v.data(),v.size()*4); };
        wipe.rows=rowsFor(9,9,9); check(wipe,R::Applied,"imagewipe rows rejected");
        wipe.rows=rowsFor(9,9,8); check(wipe,R::InvalidParameters,"imagewipe short rule rows accepted");
        wipe.rows=rowsFor(10,9,9); check(wipe,R::InvalidParameters,"imagewipe edge past rule width accepted");
        wipe.rows=rowsFor(-1,9,9); check(wipe,R::InvalidParameters,"imagewipe negative edge accepted");
        w.mapWidth=1;w.mapHeight=8; wipe.rows=rowsFor(9,8,8);
        check(wipe,R::InvalidParameters,"imagewipe band outside kept rule columns accepted");
        w.mapWidth=0;w.mapHeight=10; wipe.rows=rowsFor(9,10,10); check(wipe,R::InvalidParameters,"imagewipe kept columns past rule width accepted");
        w.mapHeight=9; w.flags=2; wipe.rows=rowsFor(9,9,9); check(wipe,R::InvalidParameters,"imagewipe unknown dir accepted");
        w.flags=0; w.offsetX=1<<29; check(wipe,R::InvalidParameters,"imagewipe huge threshold accepted");
        w.offsetX=3; wipe.table=bytes(4); check(wipe,R::InvalidParameters,"imagewipe stray table accepted");
    }
    {
        auto make=[](int kind,int w,int h) { TVPLayerTransitionOperation o; auto& q=o.params;
            q.kind=kind;q.frameWidth=16;q.frameHeight=12;q.left=2;q.top=1;q.width=w;q.height=h;
            q.destLeft=1;q.destTop=1;return o; };
        auto check=[&](const TVPLayerTransitionOperation& o,TVPLayerTransitionResult want,const char* message) {
            require(layer_transition::Validate(o,20,20,16,12,16,12)==want,message); };
        using R=TVPLayerTransitionResult;
        auto ints=[](const std::vector<int32_t>& v) { return TVPMakeTransitionBytes(v.data(),v.size()*4); };
        // spin: 3 int32 per Process column.
        auto spin=make(13,10,6); check(spin,R::InvalidParameters,"spin missing rows accepted");
        std::vector<int32_t> cols(30); for(int i=0;i<10;++i) { cols[i*3]=0; cols[i*3+1]=i; cols[i*3+2]=256; }
        spin.rows=ints(cols); check(spin,R::Applied,"spin rows rejected");
        { auto v=cols; v.pop_back(); spin.rows=ints(v); check(spin,R::InvalidParameters,"spin short rows accepted"); }
        { auto v=cols; v[3]=2; spin.rows=ints(v); check(spin,R::InvalidParameters,"spin bad source accepted"); }
        { auto v=cols; v[4]=16; spin.rows=ints(v); check(spin,R::InvalidParameters,"spin column past source width accepted"); }
        { auto v=cols; v[3]=-1; v[4]=99; spin.rows=ints(v); check(spin,R::Applied,"spin unused column rejected"); }
        { auto v=cols; v[5]=1<<21; spin.rows=ints(v); check(spin,R::InvalidParameters,"spin huge slope accepted"); }
        // multiripple: table = uint16 map padded to 4 bytes + 2*len int32; rows = count, base, 4 per ripple.
        auto ripple=make(15-1,10,6); auto& q=ripple.params; q.driftOffset=4;
        const size_t mapInts=(16*12*2+3)/4;
        auto table=[&](size_t len,int32_t fill=0) { return ints(std::vector<int32_t>(mapInts+len*2,fill)); };
        ripple.table=table(4); ripple.rows=ints({1,5,3,4,10,2}); check(ripple,R::Applied,"multiripple rejected");
        ripple.table=table(3); check(ripple,R::InvalidParameters,"multiripple short table accepted");
        ripple.table=table(4); ripple.rows=ints({1,5,3,4,10}); check(ripple,R::InvalidParameters,"multiripple short rows accepted");
        ripple.rows=ints({21,0}); check(ripple,R::InvalidParameters,"multiripple ripple count over 20 accepted");
        ripple.rows=ints({1,5,16,4,10,2}); check(ripple,R::InvalidParameters,"multiripple centre outside frame accepted");
        ripple.rows=ints({1,5,3,4,10,256}); check(ripple,R::InvalidParameters,"multiripple drift over 255 accepted");
        ripple.rows=ints({1,-1,3,4,10,2}); check(ripple,R::InvalidParameters,"multiripple negative base accepted");
        ripple.rows=ints({1,5,3,4,10,2}); ripple.table=table(4,1<<23); check(ripple,R::InvalidParameters,"multiripple huge table value accepted");
        q.driftOffset=0; ripple.table=table(0); check(ripple,R::InvalidParameters,"multiripple empty drift table accepted");
    }
    {
        TVPLayerTransitionOperation book; auto& q=book.params;
        q.kind=15;q.frameWidth=16;q.frameHeight=12;q.left=2;q.top=1;q.width=10;q.height=6;q.destLeft=1;q.destTop=1;
        q.phase=3;q.blockSize=40;
        auto check=[&](TVPLayerTransitionResult want,const char* message) {
            require(layer_transition::Validate(book,20,20,16,12,16,12)==want,message); };
        check(TVPLayerTransitionResult::Applied,"book rejected");
        q.phase=0; check(TVPLayerTransitionResult::InvalidParameters,"book phase 0 accepted");
        q.phase=8; check(TVPLayerTransitionResult::InvalidParameters,"book finished phase accepted");
        q.phase=3; q.flags=2; check(TVPLayerTransitionResult::InvalidParameters,"book unknown direction accepted");
        q.flags=1; q.blockSize=257; check(TVPLayerTransitionResult::InvalidParameters,"book huge shade accepted");
        q.blockSize=40; book.rows=TVPMakeTransitionBytes(&q.phase,4); check(TVPLayerTransitionResult::InvalidParameters,"book stray rows accepted");
    }
    // extNagano Blend() equals the shared transition blend for every ratio.
    {   uint32_t seed=7;
        for(int ratio=0;ratio<256;++ratio) for(int i=0;i<64;++i) {
            seed=seed*1664525u+1013904223u; const uint32_t a=seed; seed=seed*1664525u+1013904223u; const uint32_t b=seed;
            require(Blend(a,b,ratio)==transition_shader::transitionBlend(a,b,ratio),"extNagano Blend differs from transitionBlend");
        }
    }
    uint32_t state=19;uint64_t pixels=0;
    const auto next=[&](){state=state*1664525u+1013904223u;return state;};
    for(int ratio=0;ratio<256;++ratio) for(int i=0;i<128;++i) {
        uint32_t a=next(),b=next(),expected=0;
        for(unsigned shift=0;shift<32;shift+=8) {
            uint32_t v=(a>>shift)&255;
            expected|=((v+((((b>>shift)&255)-v)*uint32_t(ratio)>>8))&255)<<shift;
        }
        require(transition_shader::transitionBlend(a,b,ratio)==expected,"extrans byte blend mismatch");++pixels;
    }
    std::cout<<"PASS transition contract and production blend: "<<pixels<<" exact pixels\n";
}

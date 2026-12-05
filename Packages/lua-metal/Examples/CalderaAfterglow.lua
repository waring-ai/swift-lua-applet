-- Caldera Afterglow. A basaltic eruption at the last light of day.
-- All distances are in scene units. Y is up and the main lava field runs towards +Z.
local common = [=[
#include <metal_stdlib>
using namespace metal;
constant float tau = 6.28318530718;
float hash2(float2 p) {
    float3 q = fract(p.xyx * float3(.1031,.1030,.0973));
    q += dot(q,q.yzx+33.33);
    return fract((q.x+q.y)*q.z);
}
float noise2(float2 p) {
    float2 i=floor(p), f=fract(p);
    f=f*f*(3-2*f);
    return mix(mix(hash2(i),hash2(i+float2(1,0)),f.x),
               mix(hash2(i+float2(0,1)),hash2(i+1),f.x),f.y);
}
float fbm(float2 p) {
    float sum=0, amp=.52;
    for (uint j=0;j<5;j++) {
        sum+=amp*noise2(p);
        p=float2(1.69*p.x+1.16*p.y,-1.16*p.x+1.69*p.y)+11.3;
        amp*=.49;
    }
    return sum;
}
]=]

local bakeSource = common .. [=[
float lattice(uint3 p, uint period, uint seed) {
    p %= period;
    uint h=(p.x*1597334677u)^(p.y*3812015801u)^(p.z*2798796415u)^seed;
    h=(h^(h>>16))*2246822519u;
    return float(h^(h>>13))*(1.0/4294967296.0);
}
float tiled(float3 uv,uint period,uint seed) {
    float3 at=uv*float(period), f=fract(at);
    f=f*f*(3-2*f);
    uint3 i=uint3(at);
    float4 a,b;
    for (uint k=0;k<4;k++) {
        uint3 c=i+uint3(0,k&1,k>>1);
        a[k]=lattice(c,period,seed);
        b[k]=lattice(c+uint3(1,0,0),period,seed);
    }
    float4 v=mix(a,b,f.x);
    return mix(mix(v.x,v.y,f.y),mix(v.z,v.w,f.y),f.z);
}
float billows(float3 uv) {
    float3 pos=uv*7., f=fract(pos);
    uint3 cell=uint3(pos);
    float d=2.;
    for (int z=-1;z<=1;z++) for (int y=-1;y<=1;y++) for (int x=-1;x<=1;x++) {
        int3 offset=int3(x,y,z);
        uint3 id=uint3(int3(cell)+offset+7);
        float3 center=.13+.74*float3(lattice(id,7,31),lattice(id,7,1123),lattice(id,7,681));
        float3 delta=float3(offset)+center-f;
        d=min(d,dot(delta,delta));
    }
    return saturate(1.-sqrt(d));
}
// Three periodic turbulence fields and a cellular field for the lobes along the smoke front.
kernel void windField(texture3d<float,access::write> field [[texture(0)]],uint3 i [[thread_position_in_grid]]) {
    float3 uv=(float3(i)+.5)/64.;
    float4 v;
    for (uint k=0;k<3;k++) {
        uint seed=7949u+k*18041u;
        v[k]=.65*tiled(uv,6,seed)+.25*tiled(uv,13,seed)+.10*tiled(uv,26,seed);
    }
    v.w=billows(uv);
    field.write(v,i);
}
float stream(float2 p,float turn,float reach,float width,float fork) {
    float2 along=float2(sin(turn),cos(turn)), across=float2(along.y,-along.x);
    float z=dot(p,along), x=dot(p,across);
    float sinuosity=(.22*sin(z*1.30+fork)+.70*sin(z*.56+fork)+.56*sin(z*.9+1.6*fork))*smoothstep(.2,4.,z);
    float banks=width*(.69+.043*max(0.,z))*(.60+.82*noise2(float2(z*1.3,fork)));
    return (abs(x-sinuosity)-banks)+max(.65-z,0.)+max(z-reach,0.)*.87;
}
// Fractured clinker is built into the relief. The angled upper faces cast silhouettes
// against the molten channels when the camera drops to the field.
float blocks(float2 p,float scale) {
    float2 grid=p*scale, cell=floor(grid), f=fract(grid);
    float top=0.;
    for (int j=-1;j<=1;j++) for (int i=-1;i<=1;i++) {
        float2 k=float2(i,j), id=cell+k;
        float seed=hash2(id+75.4);
        float2 q=f-k-.18-.62*float2(hash2(id),hash2(id+18.));
        float angle=seed*tau;
        q=float2(dot(q,float2(cos(angle),sin(angle))),dot(q,float2(-sin(angle),cos(angle))));
        float facets=max(abs(q.x)*1.3,max(abs(q.y)*.85,abs(q.x*.62+q.y*.77)));
        float size=.12+.34*seed*seed;
        float roof=min((size-facets)*2.7,size*.59+.34*q.x-.17*q.y);
        top=max(top,roof*(.6+seed));
    }
    return top/scale;
}
kernel void relief(texture2d<float,access::write> map [[texture(0)]],
                   uint2 pixel [[thread_position_in_grid]]) {
    float2 p=((float2(pixel)+.5)/float2(map.get_width(),map.get_height())-.5)*48.;
    float r=length(p), theta=atan2(p.x,p.y);
    float b=fbm(p*.82), c=fbm(p*.27+18.6);
    float flutes=.55*sin(theta*7.+c*5.)+.30*sin(theta*13.-b*4.)+.15*sin(theta*21.);
    float rim=1.19+.15*flutes+.10*sin(theta*3.);
    float rr=max(0.,r-rim);
    float cone=3.56*exp(-rr*(.24+.025*flutes));
    float face=smoothstep(.42,rim,r);
    float h=mix(2.56,cone,face);
    h+=(b-.49)*(.42+.70*smoothstep(1.,4.,r))+(c-.5)*.54;
    h+=face*(.22*flutes*exp(-rr*.23)+.14*(1-abs(2*noise2(p*3.2)-1)));
    // A broad channel splits at the foot of the cone. Smaller spillways drain other sides.
    float river=stream(p,.16,19.,.72,0.);
    river=min(river,stream(p,-.64,13.,.23,1.3));
    river=min(river,stream(p,1.21,11.,.23,4.7));
    river=min(river,stream(p,-2.62,9.,.29,.8));
    river=min(river,stream(p,2.52,10.,.21,2.7));
    river=min(river,stream(p-float2(.36,5.6),.83,6.6,.18,2.4)+max(0.,3.8-p.y));
    river=min(river,r-.69-.06*sin(5*theta));
    river+=(b-.47)*.34+.055*(noise2(p*11.)-.5);
    float bed=smoothstep(-.4,.15,river);
    h-=.18*(1-bed);
    float talus=blocks(p,1.8)+blocks(p+17.1,4.7);
    h+=talus*bed;
    float shoulder=1.16*exp(-dot((p-float2(-4.,-1.6))*float2(.35,.47),
                                 (p-float2(-4.,-1.6))*float2(.35,.47)));
    h+=shoulder;
    // Outlying scoria ridges break up the far apron beneath the distant mountains.
    h+=(1.-smoothstep(-13.,-4.,p.y))*(.50+2.7*c+.82*b);
    h+=.095*exp(-abs(river-.08)*7.)*(.45+b);
    map.write(float4(h,river,b,c),pixel);
}
]=]

local function texture(w,h,format)
    return metal.makeTextureDescriptor{width=w,height=h,pixelFormat=format,shaderWrite=true}
end
local turbulence=metal.makeTextureDescriptor{
    type="3d",width=64,height=64,depth=64,pixelFormat="bgra8Unorm",shaderWrite=true
}
local terrain=texture(1024,1024,"rgba16Float")
local windBake=metal.makeComputePipelineState(bakeSource,"windField")
local reliefBake=metal.makeComputePipelineState(bakeSource,"relief")
metal.compute3D(windBake,64,64,64,{},{[0]=turbulence})
metal.compute2D(reliefBake,1024,1024,{},{[0]=terrain})

local sceneSource = common .. [=[
struct View { float4 eyeTime, right, up, forward, size; };
using Map=texture2d<float,access::sample>;
using Wind=texture3d<float,access::sample>;
constexpr sampler edge(coord::normalized,filter::linear,address::clamp_to_edge);
constexpr sampler tile(coord::normalized,filter::linear,address::repeat);
float4 ground(Map m,float2 p) { return m.sample(edge,p/48.+.5); }
float heightAt(Map m,float2 p) { return ground(m,p).r; }

// Search down to the height field, then bisect to retain sharp overlaps at the crater lip.
float terrainHit(Map m,float3 eye,float3 dir) {
    float3 inv=1./select(dir,float3(.00001),abs(dir)<.00001);
    float3 a=(float3(-23.95,-2.,-23.95)-eye)*inv, b=(float3(23.95,5.2,23.95)-eye)*inv;
    float3 lo=min(a,b), hi=max(a,b);
    float t=max(.02,max(lo.x,max(lo.y,lo.z))), prev=t;
    float end=min(hi.x,min(hi.y,hi.z));
    for (uint i=0;i<172 && t<end;i++) {
        float3 p=eye+dir*t;
        float clearance=p.y-heightAt(m,p.xz);
        if (clearance<.009) {
            for (uint j=0;j<6;j++) {
                float mid=(prev+t)*.5;
                float3 q=eye+dir*mid;
                if (q.y>heightAt(m,q.xz)) prev=mid; else t=mid;
            }
            return t;
        }
        prev=t;
        t+=clamp(clearance*.60,.036,1.38);
    }
    return 90.;
}
float3 sky(float3 rd) {
    float angle=atan2(rd.x,rd.z), elev=rd.y;
    float3 sun=normalize(float3(-.16,.093,-1.));
    float alignment=saturate(dot(rd,sun));
    float halo=pow(alignment,11.);
    float3 horizon=mix(float3(.142,.116,.174),float3(.62,.226,.083),halo);
    float3 col=mix(horizon,float3(.016,.039,.110),smoothstep(-.02,.285,elev));
    col+=float3(.21,.105,.055)*pow(alignment,40.);
    float2 horizonRay=rd.xz/max(length(rd.xz),.001);
    float2 cloud=float2(dot(horizonRay,float2(.91,.42))*4.,elev*25.);
    float veil=fbm(cloud+float2(fbm(cloud*.49)*1.6,0));
    col=mix(col,float3(.152,.136,.181),.54*smoothstep(.42,.70,veil));
    col+=float3(.29,.12,.038)*halo*smoothstep(.48,.72,veil);
    float disc=dot(rd-sun,rd-sun);
    col+=float3(2.4,1.23,.49)*(1.-smoothstep(.000070,.000085,disc))*(1.-.77*veil);
    // Each distant ridge carries an exposed face, folded spurs, and a hazy foot.
    for (int i=0;i<4;i++) {
        float f=float(i);
        float2 along=horizonRay*(5.+f*2.7)+float2(f*17.,4.);
        float ridge=.039-.027*f+.109*(fbm(along*1.8)-.43)+.015*sin(9*angle+f);
        float below=max(0.,ridge-elev);
        float slope=fbm(along*3.1+float2(below*24.,-below*18.));
        float face=smoothstep(.28,.65,slope+.13*sin(dot(along,float2(19.,7.3))+below*72.));
        float3 rock=mix(float3(.122,.102,.159),float3(.030,.042,.076),f/3.);
        float spurs=fbm(along*19.+float2(below*62.,below*31.));
        rock*=.65+.37*face+.30*spurs;
        rock+=float3(.045,.018,.009)*halo*(.48+.65*face);
        rock=mix(rock,horizon,.13+.27*(1.-f/3.)+.15*saturate(below*11.));
        col=mix(col,rock,1.-smoothstep(ridge-.0012,ridge+.0012,elev));
    }
    return col;
}
float plateEdge(float2 p) {
    float2 cell=floor(p), f=fract(p);
    float first=9., second=9.;
    for (int z=-1;z<=1;z++) for (int x=-1;x<=1;x++) {
        float2 k=float2(x,z);
        float2 point=k+.18+.64*float2(hash2(cell+k),hash2(cell+k+32.7))-f;
        float d=dot(point,point);
        if (d<first) { second=first; first=d; } else second=min(second,d);
    }
    return sqrt(second)-sqrt(first);
}
float3 molten(float2 uv,float bank) {
    float folds=noise2(uv*5.+float2(1,2)*noise2(uv*3.));
    float seams=plateEdge(uv*6.2+float2(folds,noise2(uv*3.8+8.))*1.6);
    float inner=1.-smoothstep(-.27,.06,bank);
    float hotCrack=1.-smoothstep(.012,.13,seams);
    float melt=saturate(inner*(.35+.59*folds)+.72*hotCrack+.25*noise2(uv*19.)-.39);
    float3 lava=mix(float3(.038,.013,.017),float3(1.95,.139,.004),smoothstep(.06,.68,melt));
    lava+=float3(3.6,1.08,.055)*smoothstep(.58,1.,melt);
    return lava;
}
float3 basalt(Map m,float3 p,float3 rd,float time,float distance) {
    float4 data=ground(m,p.xz);
    float2 e=float2(.049,0);
    float2 slope=float2(heightAt(m,p.xz+e)-heightAt(m,p.xz-e),
                        heightAt(m,p.xz+e.yx)-heightAt(m,p.xz-e.yx))/(2*e.x);
    float grain=fbm(p.xz*12.7), pits=noise2(p.xz*54.);
    float2 crust=p.xz*4.4+.68*float2(noise2(p.xz*3.),noise2(p.xz*3.+24.));
    float plates=plateEdge(crust);
    float ridges=sin(dot(p.xz,float2(2.8,4.6))+p.y*26.+6.*data.b);
    float3 n=normalize(float3(-slope.x+.41*(grain-.49),1.,-slope.y+.31*(pits-.5)));
    float3 light=normalize(float3(-.55,.47,-.68));
    float lit=saturate(dot(n,light));
    float3 stone=mix(float3(.012,.017,.031),float3(.083,.070,.078),
        saturate(.34*data.b+.48*grain+.23*ridges+.14*smoothstep(.03,.24,plates)));
    // Cool glass in the fractures and rust-red scoria on the exposed upper faces.
    float fissure=1.-smoothstep(.007,.105,plates);
    float dust=smoothstep(.55,.78,data.b+.14*grain)*saturate(n.y);
    stone=mix(stone,float3(.113,.066,.059),dust*.49);
    stone*=(.47+.79*grain+.38*pits)*(1.-.41*fissure);
    float3 col=stone*(float3(.34,.47,.68)+float3(1.85,1.13,.77)*lit);
    float rimLight=pow(saturate(dot(reflect(rd,n),light)),13.);
    col+=float3(.092,.065,.060)*rimLight*(.3+.7*grain);
    float range=length(p-float3(0,3.8,0));
    float flicker=.90+.10*sin(time*4.+sin(time*2.3));
    col+=float3(1.3,.24,.028)*flicker/(1.+range*range*.72)*
         (.30+saturate(dot(n,normalize(float3(0,4.9,0)-p))));
    float bank=data.g;
    col+=float3(.48,.058,.005)*exp(-max(0.,bank)*7.5)*(.36+.64*grain);
    if (bank<.09) {
        constexpr float outlets[]={.16,-.64,1.21,-2.62,2.52};
        float2 downstream=float2(0,1);
        float best=-100.;
        for (int i=0;i<5;i++) {
            float2 axis=float2(sin(outlets[i]),cos(outlets[i]));
            float score=dot(p.xz,axis);
            if (score>best) { best=score; downstream=axis; }
        }
        // Each stream has its own constant direction. The pond churns around the vent.
        if (length(p.xz)<.84) downstream=float2(.22,.31);
        float3 lava=molten(p.xz-.11*time*downstream,bank);
        col=mix(col,lava,1.-smoothstep(-.05,.08,bank));
    }
    float haze=1.-exp(-.006*distance);
    return mix(col,float3(.12,.106,.133),haze);
}

float4 eddies(Wind w,float3 p,float t) {
    float3 uv=p*.116+float3(-t*.018,-t*.073,t*.012);
    float3 warp=w.sample(tile,uv*.63).yzw-.5;
    float4 large=w.sample(tile,uv+warp*.18);
    float4 small=w.sample(tile,uv*2.84+large.zxy*.26+float3(0,-t*.039,0));
    float4 fine=w.sample(tile,uv*7.42+small.xyz*.13);
    float4 folds=1.-abs(2.*w.sample(tile,uv*15.1+fine.yzx*.29)-1.);
    return large*.53+small*.27+fine*.15+(folds-.30)*.05;
}
float2 axisAt(float h) {
    return float2(.086*h+.040*h*h+.14*sin(1.7*h),-.042*h+.12*sin(h*1.8));
}
float ashShape(float3 p,float4 n,float t) {
    float h=p.y-2.85;
    float2 axis=axisAt(max(h,0.));
    float r=length((p.xz-axis)*float2(.92,1.07));
    float radius=.67+.19*max(h,0.);
    float phase=h*.52-t*.17;
    radius+=.16*sin(phase*tau)+.08*sin(4.6*h-t*.9);
    float core=min(radius-r,8.0+.38*sin(p.x*1.8+p.z*.8)-p.y);
    // Overlapping wind-stretched billows make a scalloped crown. The ellipsoids
    // cycle their buoyancy continuously while small eddies erode the perimeter.
    for (int i=0;i<7;i++) {
        float k=float(i), a=k*2.40+.28*sin(.5*t+k);
        float level=3.55+k*.43+.16*sin(.77*t+1.9*k);
        float2 offset=float2(cos(a),sin(a))*(.50+.13*k);
        float2 xz=p.xz-axisAt(level)-offset;
        float3 q=float3(xz.x*.83,(h-level)*1.12,xz.y);
        core=max(core,1.03+.082*k-length(q));
    }
    return min(h+.36,core)+(n.x-.51)*3.95+(n.y-.5)*1.20+(n.w-.47)*2.8;
}
float fireShape(float3 p,float4 n,float time,float pressure) {
    float h=max(.01,(p.y-2.39)/(1.+.42*pressure));
    float2 drift=float2(.17*h+.13*sin(2.5*h-time*2.),.07*sin(3.*h-time*2.6));
    float2 q=(p.xz-drift)/(1.+.32*pressure);
    float pulse=.5+.5*sin(time*2.1-h*1.2+1.1*sin(time*.8));
    float main=.74-length(q*float2(1.,1.13))-.169*h+.18*pulse;
    float shear=atan2(q.x,q.y)*3.+h*2.7-time*3.1;
    main+=.21*sin(shear)*smoothstep(.16,1.4,h);
    float a=.37-length(q-float2(-.37-.17*h,.23))-.055*h;
    float b=.35-length(q-float2(.42+.16*h,-.16))-.066*h;
    float tongues=max(main,max(a,b))+(n.y-.51)*3.9+(n.z-.5)*1.0;
    return min(tongues,3.7+.85*pulse-h+(n.x-.5)*5.);
}
// Ground-hugging steam vents share the same integration as the ash column. A
// surface between the camera and a vent truncates its optical path automatically.
float steamVent(float3 p,float3 origin,float phase) {
    float h=p.y-origin.y;
    float2 center=origin.xz+float2(.18*h+.36*h*h,.10*h+.09*sin(h*5.+phase));
    float radius=.14+.26*h;
    return min(min(h+.12,2.1-h),radius-length(p.xz-center));
}
struct Medium { float3 radiance; float through; float2 refraction; };
Medium integrate(Wind w,Map m,float3 eye,float3 dir,float hit,float time,float pressure,float jitter) {
    float3 inv=1./select(dir,float3(.00001),abs(dir)<.00001);
    float3 a=(float3(-4.4,.15,-4.2)-eye)*inv, b=(float3(7.7,10.6,7.3)-eye)*inv;
    float3 lo=min(a,b), hi=max(a,b);
    float enter=max(0.,max(lo.x,max(lo.y,lo.z)));
    float end=min(hit,min(hi.x,min(hi.y,hi.z)));
    Medium out={float3(0),1.,float2(0)};
    if (end<=enter) return out;
    float step=clamp((end-enter)/76.,.048,.13);
    float3 eastVent=float3(1.17,heightAt(m,float2(1.17,5.18)),5.18);
    float3 westVent=float3(-2.20,heightAt(m,float2(-2.20,3.63)),3.63);
    float3 sun=normalize(float3(-.76,.64,-.25));
    for (float d=enter+jitter*step;d<end && out.through>.008;d+=step) {
        float3 p=eye+dir*d;
        float h=p.y-2.85;
        float vent=max(steamVent(p,eastVent,1.2),steamVent(p,westVent,3.7));
        bool column=h>-.56 && length(p.xz-axisAt(max(h,0.)))<3.7;
        if (!column && vent<-.34) continue;
        float4 n=eddies(w,p,time);
        float ash=ashShape(p,n,time);
        float flame=fireShape(p,n,time,pressure);
        float crownFade=1.-smoothstep(9.65,10.55,p.y);
        float soot=smoothstep(-.17,.69,ash)*(.93+2.35*n.w)*smoothstep(-.6,.9,h)*crownFade;
        float fuel=smoothstep(-.095,.44,flame)*smoothstep(-.7,-.15,h);
        float steam=smoothstep(-.09,.34,vent+(n.z-.5)*2.5)*(.19+.58*smoothstep(.36,.66,n.y));
        float hotAir=exp(-1.5*abs(flame))*(1.-smoothstep(2.4,4.,h))*smoothstep(-.6,.1,h);
        out.refraction+=out.through*step*hotAir*(n.yz-.5);

        if (soot+fuel+steam<.001) continue;
        float extinction=soot+1.70*fuel+steam;
        float absorb=1.-exp(-extinction*min(step,end-d));
        float3 probe=p+sun*.54;
        float shadow=ashShape(probe,eddies(w,probe,time),time);
        float farShadow=ashShape(probe+sun*.73,eddies(w,probe+sun*.73,time),time);
        float direct=exp(-max(0.,shadow+.14)*2.5-max(0.,farShadow)*1.45);
        float heat=exp(-.82*max(0.,h-1.10)-.94*length(p.xz-float2(.2,0)));
        float emberLight=heat*(.85+.22*sin(time*3.4-h*2.1));
        float rind=saturate(.58+2.6*(n.w-.47));
        direct*=.72+.54*rind;
        float3 scatter=float3(.022,.031,.050)*(.62+.62*n.x)
                      +float3(.30,.188,.144)*direct
                      +float3(2.7,.35,.024)*emberLight;
        float temperature=saturate(.40+flame*.78-.065*h+.31*(n.y-.42));
        float3 emission=mix(float3(.96,.025,.001),float3(5.2,.56,.008),smoothstep(.18,.73,temperature));
        emission+=float3(3.4,1.91,.15)*smoothstep(.67,.98,temperature);
        out.radiance+=out.through*absorb*(scatter*soot+emission*fuel*1.70+steam*float3(.39,.30,.29))/extinction;
        out.through*=1.-absorb;
    }
    return out;
}
kernel void eruption(constant View& v [[buffer(0)]],Map m [[texture(0)]],
                     Wind wind [[texture(1)]],texture2d<float,access::write> hdr [[texture(2)]],
                     texture2d<float,access::write> visibility [[texture(3)]],uint2 p [[thread_position_in_grid]]) {
    float2 uv=((float2(p)+.5)/v.size.xy*2.-1.)*float2(v.size.z,-1.);
    float3 rd=normalize(v.forward.xyz+v.size.w*(uv.x*v.right.xyz+uv.y*v.up.xyz));
    float t=terrainHit(m,v.eyeTime.xyz,rd);
    float3 behind=t<89. ? basalt(m,v.eyeTime.xyz+rd*t,rd,v.eyeTime.w,t) : sky(rd);
    Medium vol=integrate(wind,m,v.eyeTime.xyz,rd,t,v.eyeTime.w,v.right.w,hash2(float2(p)+.5));
    hdr.write(float4(vol.radiance+vol.through*behind,1),p);
    visibility.write(float4(t,vol.through,vol.refraction),p);
}
]=]

local displaySource=common .. [=[
struct View { float4 eyeTime, right, up, forward, size; };
constexpr sampler pixels(coord::pixel,filter::linear,address::clamp_to_edge);
struct Screen { float4 p [[position]]; float2 uv; };
vertex Screen screen(uint i [[vertex_id]]) {
    constexpr float2 corners[]={{-1,-1},{3,-1},{-1,3}};
    return {float4(corners[i],0,1),corners[i]*float2(.5,-.5)+.5};
}
kernel void glow(texture2d<float> hdr [[texture(0)]],texture2d<float,access::write> dst [[texture(1)]],
                 constant float4& sizes [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    float2 center=(float2(p)+.5)*sizes.xy/sizes.zw;
    float3 light=0.;
    float weights=0.;
    for (int j=-3;j<=3;j++) for (int i=-3;i<=3;i++) {
        float2 offset=float2(i,j);
        float w=exp(-dot(offset,offset)*.22);
        float3 c=hdr.sample(pixels,clamp(center+offset*max(1.3,sizes.y*.006),.5,sizes.xy-.5)).rgb;
        light+=w*max(c-.86,0.);
        weights+=w;
    }
    dst.write(float4(light/weights,1),p);
}
float3 film(float3 c) {
    return pow(saturate(c*(2.51*c+.03)/(c*(2.43*c+.59)+.14)),float3(.4545));
}
fragment float4 photograph(Screen s [[stage_in]],texture2d<float> hdr [[texture(0)]],texture2d<float> glow [[texture(1)]],
                           texture2d<float> visibility [[texture(2)]],constant float4& sizes [[buffer(0)]]) {
    float2 at=clamp(s.uv*sizes.xy,.5,sizes.xy-.5);
    float2 shimmer=visibility.sample(pixels,at).ba*min(11.,sizes.y*.019);
    float3 c=hdr.sample(pixels,clamp(at+shimmer,.5,sizes.xy-.5)).rgb;
    float3 bloom=glow.sample(pixels,clamp(s.uv*sizes.zw,.5,sizes.zw-.5)).rgb;
    float2 lens=s.uv-.5;
    c=(c+.21*bloom)*(1.-.33*dot(lens,lens));
    return float4(film(c)+(.8/255.)*(hash2(floor(s.p.xy))-.5),1);
}
struct Spark { float4 p [[position]]; float2 uv; float4 tint; float2 depth; };
vertex Spark tephra(uint i [[vertex_id]],uint id [[instance_id]],constant View& v [[buffer(0)]]) {
    constexpr float2 corners[]={{-1,-1},{1,-1},{1,1},{-1,-1},{1,1},{-1,1}};
    float2 uv=corners[i];
    float s=float(id), t=v.eyeTime.w;
    float3 rand=float3(hash2(float2(s,3)),hash2(float2(s,19)),hash2(float2(s,41)));
    float angle=tau*rand.x, phase=hash2(float2(s,61));
    float lifetime=1.0+1.85*rand.y;
    float age=fract(t/lifetime+phase)*lifetime;
    float2 bearing=float2(cos(angle),sin(angle));
    float2 origin=bearing*.29+(rand.y-.5)*float2(.42,.18);
    float speed=(.20+1.05*rand.z)*(1.+.39*v.right.w);
    float3 velocity=float3(bearing.x*speed,(2.1+2.55*rand.y)*(1.+.32*v.right.w),bearing.y*speed);
    float3 p=float3(origin.x,2.91,origin.y)+velocity*age;
    p.y-=1.75*age*age;
    velocity.y-=3.5*age;
    float radius=.006+.027*pow(rand.z,4.);
    float brightness=(1.-age/lifetime)*.78+.22;
    if (id>=1500) {
        // A coherent train of cooling droplets follows each larger ejected bomb.
        // Stepping backwards along the parabola keeps trails curved even on a frozen frame.
        uint bomb=(id-1500)/12, segment=(id-1500)%12;
        float b=float(bomb);
        float cycle=2.2+1.5*hash2(float2(b,63));
        float clock=t/cycle+hash2(float2(b,17)), head=fract(clock)*cycle;
        float launch=floor(clock);
        float fan=tau*hash2(float2(b,launch+81.));
        float2 side=float2(cos(fan),sin(fan));
        float tail=float(segment)/11.;
        float age=head-tail*.19;
        float speed=(1.03+1.72*hash2(float2(b+22.,launch)))*(1.+.27*v.right.w);
        float lift=(3.16+1.91*hash2(float2(b,launch+13.)))*(1.+.29*v.right.w);
        p=float3(side.x*.43,3.10,side.y*.43)+age*float3(side.x*speed,lift,side.y*speed);
        p.y-=2.02*age*age;
        velocity=float3(side.x*speed,lift-4.04*age,side.y*speed);
        radius=(.011+.014*hash2(float2(b,32)))*(1.-.72*tail);
        brightness=(.98-.76*tail)*smoothstep(0.,.04,age)*(1.-smoothstep(1.7,2.52,age));
    } else if (id%6==0) {
        // Fine ash is entrained in the plume, while larger hot bombs follow ballistic arcs.
        float a=fract(t*(.092+.048*rand.y)+phase);
        float h=6.9*a;
        float swirl=angle+a*3.1+sin(a*7.+angle)*.42;
        float r=.46+a*(.85+1.9*rand.z);
        p=float3(.10*h+.039*h*h+cos(swirl)*r,3.15+h,sin(swirl)*r);
        velocity=float3(.3+1.6*a,1.3,.24*cos(swirl));
        radius*=.73;
        brightness=.60*(1.-a);
    }
    float3 rel=p-v.eyeTime.xyz;
    float z=dot(rel,v.forward.xyz);
    float2 pos=float2(dot(rel,v.right.xyz),dot(rel,v.up.xyz));
    float2 trail=normalize(float2(dot(velocity,v.right.xyz),dot(velocity,v.up.xyz))+.00001);
    float2 width=float2(-trail.y,trail.x);
    float px=max(radius,z*v.size.w/v.size.y*.61);
    pos+=trail*uv.y*(px+length(velocity)*.008)+width*uv.x*px;
    float2 clip=pos/(v.size.w*float2(v.size.z,1.));
    float3 tint=mix(float3(.82,.18,.035),float3(1.,.88,.46),brightness*brightness);
    float plumeDepth=dot(float3(.3,clamp(p.y,3.,8.),0)-v.eyeTime.xyz,v.forward.xyz);
    return {float4(clip,0,z),uv,float4(tint,brightness),float2(length(rel),z-plumeDepth)};
}
fragment float4 cinder(Spark s [[stage_in]],texture2d<float> visibility [[texture(0)]],
                       constant float4& viewport [[buffer(0)]]) {
    float2 depth=visibility.sample(pixels,clamp(s.p.xy*viewport.xy/viewport.zw,.5,viewport.xy-.5)).rg;
    float shape=saturate(1.-dot(s.uv,s.uv));
    float veil=pow(max(.004,depth.y),smoothstep(-2.2,1.1,s.depth.y));
    float alpha=shape*s.tint.w*veil*smoothstep(-.02,.08,depth.x-s.depth.x);
    return float4(s.tint.rgb,alpha);
}
]=]

local eruption=metal.makeComputePipelineState(sceneSource,"eruption")
local bloom=metal.makeComputePipelineState(displaySource,"glow")
local display=metal.makeRenderPipelineState(displaySource,"screen","photograph")
local embers=metal.makeRenderPipelineState(displaySource,"tephra","cinder",{blend="alpha"})
local hdr=texture(1280,896,"rgba16Float")
local visibility=texture(1280,896,"rgba16Float")
local glow=texture(320,224,"rgba16Float")

local yaw,pitch,radius,focus,center,centerZ
local anchorX,anchorY,anchorWidth,anchorHeight
local paused,lastTime,time=false,nil,3.4
local pulseStart
local function erupt()
    pulseStart=time
    paused=false
end
local function camera(azimuth,elevation,distance,height,centerX,z)
    yaw,pitch,radius,focus,center=azimuth,elevation,distance,height,centerX
    centerZ=z or 0
    anchorX=nil
end
local function overlook() camera(-.23,.115,19.5,4.86,1.05) end
local function vent() camera(.71,.32,10.6,4.55,.18) end
local function lavaField() camera(-.80,.28,8.4,1.87,.45,3.6) end
overlook()
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end

local function expose(width,height,time,still)
    local budget=still and 1024000 or 720000
    local scale=math.min(1,1280/width,896/height,math.sqrt(budget/(width*height)))
    local w,h=math.max(1,math.floor(width*scale)),math.max(1,math.floor(height*scale))
    local gw,gh=(w+3)//4,(h+3)//4
    local cx,sx,cy,sy=math.cos(yaw),math.sin(yaw),math.cos(pitch),math.sin(pitch)
    local aspect=width/height
    local lens=.343*math.max(1,.86/aspect)
    local age=pulseStart and time-pulseStart or 10
    local boost=math.max(0,1-age/6)
    local pressure=.32*(.5+.5*math.sin(time*.83))^3+boost*math.min(1,age*3)
    local uniforms=string.pack("<ffffffffffffffffffff",
        center+radius*sx*cy,focus+radius*sy,centerZ+radius*cx*cy,time,
        cx,0,-sx,pressure, -sx*sy,cy,-cx*sy,0, -sx*cy,-sy,-cx*cy,0, w,h,aspect,lens)
    metal.compute2D(eruption,w,h,{[0]=uniforms},{[0]=terrain,[1]=turbulence,[2]=hdr,[3]=visibility})
    local sizes=string.pack("<ffff",w,h,gw,gh)
    metal.compute2D(bloom,gw,gh,{[0]=sizes},{[0]=hdr,[1]=glow})
    return function(e)
        e:setFragmentBytes(0,sizes)
        e:setFragmentTexture(0,hdr)
        e:setFragmentTexture(1,glow)
        e:setFragmentTexture(2,visibility)
        e:drawPrimitives("triangle",0,3)
        e:setRenderPipelineState(embers)
        e:setVertexBytes(0,uniforms)
        e:setFragmentTexture(0,visibility)
        e:setFragmentBytes(0,string.pack("<ffff",w,h,width,height))
        e:drawPrimitives("triangle",0,6,2004)
    end
end

local function animate(frame)
    local dt=lastTime and clamp(frame.elapsed-lastTime,0,.12) or 0
    lastTime=frame.elapsed
    local input=frame.input
    if input and input.captured then
        if input.keys.pressed.space then paused=not paused end
        radius=clamp(radius*math.exp(-.029*input.scrollY),7.,23.)
        if input.buttons.down.left then
            if anchorX and not input.buttons.pressed.left and anchorWidth==frame.width and anchorHeight==frame.height then
                yaw=yaw-(input.x-anchorX)*3/frame.height
                pitch=clamp(pitch+(input.y-anchorY)*2.1/frame.height,.09,.83)
            end
            anchorX,anchorY,anchorWidth,anchorHeight=input.x,input.y,frame.width,frame.height
        else
            anchorX=nil
        end
    else
        anchorX=nil
    end
    if not paused then time=time+dt end
    metal.present(display,expose(frame.width,frame.height,time,paused))
end
function render()
    return ui.vstack{spacing=8,
        ui.canvas{id="caldera",height=480,interactive=true,on_frame=animate},
        ui.hstack{spacing=8,
            ui.button{"Overlook",id="overlook",on_tap=overlook},
            ui.button{"Crater rim",id="vent",on_tap=vent},
            ui.button{"Lava field",id="field",on_tap=lavaField},
            ui.button{"Trigger eruption",id="erupt",on_tap=erupt}
        },
        ui.text{"Drag to orbit · Scroll to zoom · Space to freeze the eruption · Esc to release"}
    }
end

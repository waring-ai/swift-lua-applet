if not metal.supportsRaytracing() then
    function render() return ui.text{"Meridian Observatory requires a GPU with Metal ray tracing."} end
    return
end

-- Meridian Observatory. Dimensions are in instrument space, with Y pointing up.
-- Each profile station supplies radius, height, and an optional finish for the following strip.
local tau, sin, cos = 2*math.pi, math.sin, math.cos
local brass, black, enamel, chart, ochre, ivory, jade, parquet = 1,2,3,4,5,6,7,8
local scaleMarks, dial, knurl, globe, gear = 1,2,3,4,5
local atlas, meshRows = {}, 0
local function turned(stations, slices, teeth)
    local vertices, row = {}, {}
    for j=1,#stations-1 do
        local a,b = stations[j],stations[j+1]
        local dr,dy = b[1]-a[1],b[2]-a[2]
        local l = math.sqrt(dr*dr+dy*dy)
        row[#row+1] = string.char(a[3] or 0, math.floor(127.5-127.5*dr/l+0.5),
            math.floor(127.5+127.5*dy/l+0.5), 255)
        local function point(station,i)
            local angle = tau*i/slices
            local r = station[1]
            if teeth and r > 0.9 and (i%4 == 0 or i%4 == 3) then r = r*0.88 end
            return string.pack("<fff",r*cos(angle),station[2],r*sin(angle))
        end
        for i=0,slices-1 do
            local p,q,r,s = point(a,i),point(b,i),point(b,i+1),point(a,i+1)
            vertices[#vertices+1] = p..q..r..p..r..s
        end
    end
    atlas[#atlas+1] = table.concat(row)..string.rep("\0",4*(32-#row))
    local mesh = {as=metal.makeTriangleAccelerationStructure(table.concat(vertices)), row=meshRows, slices=slices}
    meshRows = meshRows+1
    return mesh
end

local base = turned({{0,0},{1.10,0},{1.18,0.04},{1.21,0.075},{1.21,0.10,black},
    {1.17,0.115},{1.17,0.135},{1.22,0.15},{1.22,0.18,enamel},{1.20,0.22,enamel},
    {1.20,0.26},{1.22,0.27},{1.22,0.29},{1.19,0.31},{1.12,0.34,enamel},
    {0.72,0.34},{0.69,0.35},{0,0.35}},120)
local column = turned({{0,0},{0.34,0},{0.34,0.04},{0.29,0.07},{0.26,0.07},{0.26,0.11},
    {0.19,0.16,black},{0.15,0.30},{0.19,0.33},{0.22,0.35},{0.22,0.38},{0.18,0.40},{0,0.40}},64)
local band = turned({{0.965,-0.032},{0.99,-0.032},{1,-0.023},{1,0.023},
    {0.99,0.032},{0.965,0.032},{0.956,0.023},{0.956,-0.023},{0.965,-0.032}},112)
local wheel = turned({{0.62,-0.045},{0.96,-0.045},{1,-0.021},{1,0.021},
    {0.96,0.045},{0.62,0.045},{0.62,-0.045}},96,true)
local spindle = turned({{0,-1},{0.88,-1},{1,-0.92},{1,0.92},{0.88,1},{0,1}},28)
local sphere = {as=metal.makeBoundingBoxAccelerationStructure(string.pack("<ffffff",-1,-1,-1,1,1,1)),slices=0,row=0}
local profiles = metal.makeTexture(32,meshRows,table.concat(atlas))

-- Columns of an affine transform, packed in the order used by Metal. Rotate about
-- the local Y axis first so the celestial globe and gears spin about their axles.
local function placement(x,y,z,sx,sy,sz,tilt,roll,spin)
    local c,s = cos(tilt or 0),sin(tilt or 0)
    local u,v = cos(roll or 0),sin(roll or 0)
    local a,b = cos(spin or 0),sin(spin or 0)
    return string.pack("<ffffffffffff",
        sx*(u*a-v*s*b),sx*(v*a+u*s*b),-sx*c*b,
        -sy*v*c,sy*u*c,sy*s,
        sz*(u*b+v*s*a),sz*(v*b-u*s*a),sz*c*a,x,y,z)
end

local center = 1.91
local function buildPose(t,setup)
    local instances, finishes, transforms = {},{},{}
    local function add(mesh,material,detail,...)
        transforms[#transforms+1] = placement(...)
        if setup then
            instances[#instances+1] = mesh.as
            finishes[#finishes+1] = string.char(detail,mesh.row,material,mesh.slices)
        end
    end
    add(spindle,parquet,0,0,-0.21,0,40,0.11,40)
    add(base,brass,dial,0,0,0,1,1,1)
    add(column,brass,knurl,0,0.35,0,1,1,1)
    -- A vertical gear train stands on the front of the instrument. The center
    -- pinion reverses against its neighbors, with six radial spokes per wheel.
    for i=1,3 do
        local x = ({-0.42,0.02,0.43})[i]
        local y = ({0.63,0.72,0.59})[i]
        local z = 0.36
        local radius = ({0.24,0.24,0.215})[i]
        local phase = (i == 2 and -1 or 1)*t*0.34 + i*0.13
        add(spindle,black,0,x,(y+0.34)/2,z-0.08,0.055,(y-0.34)/2,0.055)
        add(wheel,i==2 and black or brass,gear,x,y,z,radius,0.49,radius,math.pi/2,0,phase)
        add(spindle,brass,knurl,x,y,z,0.062,0.104,0.062,math.pi/2)
        add(sphere,ivory,0,x,y,z+0.105,0.030,0.030,0.017)
        for k=0,2 do
            local a = phase+k*math.pi/3
            add(spindle,brass,0,x,y,z,0.012,radius*0.72,0.012,0,math.pi/2+a)
        end
    end
    -- Fixed meridian cradle, inclined ecliptic and rotating longitude cage.
    add(band,brass,scaleMarks,0,center,0,1.34,1.75,1.34,math.pi/2)
    add(band,brass,scaleMarks,0,center,0,1.20,2.4,1.20,0.12,-0.30)
    add(band,brass,0,0,center,0,0.88,0.8,0.88,1.03+0.22*sin(t*0.15),-0.64,0)
    add(spindle,brass,knurl,0,center,0,0.047,1.32,0.047,0,-0.18)
    add(sphere,chart,globe,0,center,0,0.69,0.69,0.69,0,-0.18,t*0.12)
    for _,sign in ipairs({-1,1}) do
        add(sphere,brass,0,sign*0.18,center+sign*0.99,0,0.105,0.13,0.105,0,-0.18)
        add(sphere,brass,0,0,center+sign*1.34,0,0.088,0.085,0.088)
    end
    -- Orbit arms carry two satellites on eccentric phases at different elevations.
    for i=1,2 do
        local a = (i == 1 and -0.43 or 2.85) + t*(i == 1 and 0.16 or -0.235)
        local r = i == 1 and 1.07 or 0.98
        local x,z = cos(a)*r,-sin(a)*r
        local y = center + (i == 1 and 0.42 or -0.41)
        add(spindle,brass,0,x/2,y-0.12,z/2,0.021,r/2,0.021,
            math.asin(-sin(a)),cos(a)>=0 and -math.pi/2 or math.pi/2)
        add(spindle,brass,0,x,y-0.065,z,0.031,0.08,0.031)
        local s = i == 1 and 0.23 or 0.145
        add(sphere,i == 1 and ochre or jade,0,x,y,z,s,s*0.95,s,0,-0.24,a)
        if i == 1 then add(band,ivory,0,x,y,z,0.36,0.23,0.36,0.06,0.32) end
    end
    -- Three leveling feet lift the housing above the drafting table.
    for i=0,2 do
        local a=tau*i/3+0.4
        add(spindle,black,knurl,0.94*cos(a),-0.040,0.94*sin(a),0.108,0.055,0.108)
    end
    -- Twelve domed screw heads are individually visible in the lacquer dial.
    for i=0,11 do
        local a = tau*i/12
        add(sphere,brass,0,1.145*cos(a),0.333,1.145*sin(a),0.027,0.014,0.027)
    end
    return table.concat(transforms),instances,table.concat(finishes)
end

local initial,children,labels = buildPose(0,true)
local scene = metal.makeInstanceAccelerationStructure(children,initial)
local finishes = metal.makeTexture(#children,1,labels)

local source = [=[
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;
constant float tau = 6.28318530718;
struct View { float4 orbit; uint4 grid; };
struct Work { View view; uint round; };
struct SphereHit { bool accepted [[accept_intersection]]; float t [[distance]]; };
[[intersection(bounding_box,triangle_data,instancing,world_space_data)]]
SphereHit ball(float3 o [[origin]], float3 d [[direction]], float lo [[min_distance]], float hi [[max_distance]]) {
    float a=dot(d,d), b=dot(o,d), disc=b*b-a*(dot(o,o)-1);
    if (disc < 0) return {false,0};
    float s=sqrt(disc), t=(-b-s)/a;
    if (t<lo) t=(-b+s)/a;
    return {t>=lo && t<=hi,t};
}
using Table = intersection_function_table<triangle_data,instancing,world_space_data>;
using Scene = instance_acceleration_structure;
using Tex = texture2d<float,access::read>;

float hash(float2 p) { return fract(sin(dot(p,float2(41.37,113.53)))*13579.27); }
float noise(float3 p) {
    float3 c=floor(p), f=fract(p); f=f*f*(3-2*f);
    float2 k=c.xy+float2(23,37)*c.z, dz=float2(23,37);
    float a=mix(hash(k),hash(k+float2(1,0)),f.x);
    float b=mix(hash(k+float2(0,1)),hash(k+1),f.x);
    k+=dz;
    float e=mix(hash(k),hash(k+float2(1,0)),f.x);
    float g=mix(hash(k+float2(0,1)),hash(k+1),f.x);
    return mix(mix(a,b,f.y),mix(e,g,f.y),f.z);
}
float terrain(float3 p) {
    return 0.53*noise(p)+0.27*noise(p*2.08+7)+0.13*noise(p*4.12-3)+0.07*noise(p*8.21);
}
float stroke(float distance,float width,float feather) {
    return 1-smoothstep(width,width+feather,abs(distance));
}
float divisions(float turns,float count) { return abs(fract(turns*count+0.5)-0.5); }
float segment(float2 p,float2 a,float2 b) {
    float2 d=b-a;
    return length(p-a-d*saturate(dot(p-a,d)/dot(d,d)));
}
// Clockmakers traditionally engrave four as IIII. Draw each numeral in its own radial sector.
float numeral(float2 p,int hour) {
    constexpr uint glyphs[]={ 0x113,1,0x11,0x111,0x1111,2,0x12,0x112,0x1112,0x31,3,0x13 };
    uint word = glyphs[hour]; // low nibble is the leftmost glyph
    int count=word>0xfff?4:word>0xff?3:word>0xf?2:1;
    float ink=0;
    for (int i=0;i<count;i++,word>>=4) {
        float2 q=p-float2((float(i)-0.5*float(count-1))*0.55,0);
        uint g=word&15;
        if (g==1) {
            ink=max(ink,stroke(segment(q,float2(0,-0.5),float2(0,0.5)),0.045,0.04));
            ink=max(ink,stroke(abs(q.y)-0.5,0.035,0.04)*step(abs(q.x),0.17));
        } else {
            float bottom=g==2?0.0:0.23;
            float a=segment(q,float2(-0.23,0.5),float2(bottom,-0.5));
            float b=segment(q,float2(0.23,0.5),float2(-bottom,-0.5));
            ink=max(ink,stroke(min(a,b),0.045,0.04));
        }
    }
    return ink;
}
// Eight engraved letters on the enamel maker's plate, in five-column type.
float makersMark(float2 p) {
    constexpr uint columns[]={127,2,12,2,127, 127,73,73,73,65, 127,9,25,41,70,
                              65,65,127,65,65, 127,65,65,34,28, 65,65,127,65,65,
                              126,9,9,9,126, 127,2,12,16,127};
    if (any(p<0) || p.x>=47 || p.y>=7) return 0;
    uint2 xy=uint2(p);
    if (xy.x%6==5) return 0;
    return float((columns[5*(xy.x/6)+xy.x%6]>>xy.y)&1);
}
float constellation(float2 p, bool hunter) {
    constexpr float2 w[]={float2(-1,0.2),float2(-0.49,-0.33),float2(0,0.40),
                          float2(0.52,-0.02),float2(0.95,0.70)};
    constexpr float2 orion[]={float2(-0.75,0.84),float2(0.48,0.98),float2(0.26,0.04),
        float2(0.03,-0.01),float2(-0.20,-0.07),float2(-0.56,-0.94),float2(0.53,-0.75)};
    if (any(abs(p)>1.12)) return 0;
    float stars=0, lines=1;
    int count=hunter?7:5;
    for (int i=0;i<count;i++) {
        float2 a=hunter?orion[i]:w[i], q=p-a;
        stars+=exp(-dot(q,q)*2600);
        if (i>0) lines=min(lines,segment(p,a,hunter?orion[i-1]:w[i-1]));
    }
    if (hunter) lines=min(lines,min(segment(p,orion[0],orion[4]),segment(p,orion[2],orion[6])));
    return stars*0.68+0.042*stroke(lines,0.003,0.011);
}
float3 sky(float3 d) {
    float up=saturate(d.y*0.9+0.22);
    float3 col=mix(float3(0.009,0.016,0.029),float3(0.020,0.041,0.075),up);
    float veil=exp(-10*abs(d.y+0.43*d.x-0.12))*terrain(d*6+5);
    col+=veil*float3(0.032,0.025,0.052);
    // A faint celestial atlas in the dome. All chart marks follow the viewing direction.
    float2 angles=float2(atan2(d.x,d.z)/tau,asin(clamp(d.y,-1.0,1.0))/tau);
    float2 cell=angles*float2(260,230);
    float2 k=floor(cell);
    float2 star=fract(cell)-0.18-0.64*float2(hash(k+9),hash(k-8));
    float rare=hash(k+31);
    float dust=exp(-dot(star,star)*350)*step(0.78,rare);
    float grid=max(stroke(divisions(angles.x,24),0.001,0.006),stroke(divisions(angles.y,32),0.001,0.008));
    col+=float3(0.13,0.20,0.24)*grid*0.06;
    if (d.z < -0.45) {
        float2 chart=d.xy/-d.z;
        float patterns=constellation((chart-float2(-0.065,-0.13))/0.072,true)
                      +constellation((chart-float2(0.68,-0.045))/0.06,false);
        col+=patterns*float3(0.39,0.54,0.68);
    }
    return col+dust*(0.06+0.38*pow(rare,12))*float3(0.77,0.85,1.0);
}
float3 studio(float3 d) {
    // Tall atelier windows and two strip lights give polished metals recognizable reflections.
    float panel=pow(saturate(dot(d,normalize(float3(-0.65,0.84,0.46)))),22.0);
    float rim=pow(saturate(dot(d,normalize(float3(0.68,0.44,-0.63)))),36.0);
    float strip=exp(-169*(d.y-0.26)*(d.y-0.26))*smoothstep(0.25,0.85,-d.x);
    return sky(d)+float3(2.8,2.28,1.57)*panel+float3(0.75,1.58,2.05)*rim+float3(0.95,0.69,0.42)*strip;
}
struct Finish { float3 base; float metal; float rough; };
Finish finish(uint id,float3 p) {
    if (id==1) return {float3(0.59,0.312,0.097),0.91,0.22};
    if (id==2) return {float3(0.076,0.105,0.132),0.82,0.31};
    if (id==3) return {float3(0.018,0.074,0.084),0.46,0.21};
    if (id==6) return {float3(0.81,0.66,0.42),0.68,0.27};
    if (id==5) {
        float w=sin(p.y*24+1.4*noise(p*5))+0.55*sin(p.y*49+2*noise(p*9));
        return {mix(float3(0.43,0.116,0.047),float3(0.93,0.65,0.35),smoothstep(-1.0,1.0,w)),0.22,0.27};
    }
    if (id==7) return {mix(float3(0.045,0.25,0.21),float3(0.30,0.61,0.49),terrain(p*4)),0.32,0.21};
    return {float3(0.04,0.06,0.07),0.22,0.24};
}
Finish cartography(float3 p) {
    p=normalize(p);
    float2 uv=float2(atan2(p.z,p.x)/tau,asin(clamp(p.y,-1.0,1.0))/tau);
    float height=terrain(p*3.1+float3(1.2,0.7,2.2));
    float land=smoothstep(0.498,0.508,height);
    float3 sea=mix(float3(0.010,0.055,0.105),float3(0.012,0.21,0.24),saturate((height-0.26)*3.2));
    float3 continents=mix(float3(0.11,0.33,0.24),float3(0.47,0.52,0.26),smoothstep(0.51,0.69,height));
    float3 color=mix(sea,continents,land);
    float coast=stroke(height-0.501,0.0025,0.007);
    float chartLines=max(stroke(divisions(uv.x,24)*max(0.2,length(p.xz)),0.009,0.018),
                         stroke(divisions(uv.y,24),0.008,0.016));
    float equator=stroke(p.y,0.003,0.006);
    return {mix(color,float3(0.84,0.57,0.24),max(coast*0.78,max(equator,chartLines*0.56))),0.26,0.20};
}
struct Surface { float3 pos; float3 n; Finish f; bool tableTop; };
using Hit = intersection_result<triangle_data,instancing,world_space_data>;
Surface surface(Hit hit,ray r,Tex profiles,Tex labels) {
    float3 point=r.origin+hit.distance*r.direction;
    float4x3 inv=hit.world_to_object_transform;
    float3 p=inv*float4(point,1);
    uint4 label=uint4(round(labels.read(uint2(hit.instance_id,0))*255));
    uint material=label.r, detail=label.b;
    float turn=atan2(p.z,p.x)/tau;
    float3 normal;
    if (hit.type==intersection_type::bounding_box) {
        normal=normalize(p);
    } else {
        uint station=hit.primitive_id/(2*label.a);
        float3 profile=profiles.read(uint2(station,label.g)).rgb;
        if (profile.b>0) material=uint(round(profile.b*255));
        float2 radial=p.xz/max(length(p.xz),1e-6);
        float2 tilt=2*profile.rg-1;
        normal=float3(radial.x*tilt.x,tilt.y,radial.y*tilt.x);
        if (detail==5 && abs(tilt.x)>0.8 && length(p.xz)>0.82) {
            uint corner=(hit.primitive_id/2)%4;
            normal+=float3(-radial.y,0,radial.x)*(corner==0?-1.35:corner==2?1.35:0.0);
        }
    }
    Finish f=detail==4?cartography(p):finish(material,p);
    float rad=length(p.xz);
    if (detail==1) {
        float mark=stroke(divisions(turn,180),0.038,0.07)*step(0.007,p.y);
        mark=max(mark,stroke(divisions(turn,36),0.055,0.048)*step(-0.009,p.y));
        f.base=mix(f.base,float3(0.086,0.049,0.026),mark);
    }
    if (detail==2 && p.y>0.329 && rad>0.72 && rad<1.135) {
        float ticks=stroke(divisions(turn,120),0.045,0.055)*step(1.060,rad);
        ticks=max(ticks,stroke(divisions(turn,24),0.028,0.02)*step(1.024,rad));
        float rings=max(stroke(rad-0.83,0.004,0.004),stroke(rad-1.11,0.004,0.004));
        float sector=turn*12;
        float glyph=numeral(float2((sector-round(sector))*5.2,(rad-0.94)*9.4),int(round(sector)+12)%12);
        f.base=mix(f.base,float3(0.90,0.62,0.28),max(ticks,max(glyph,rings)));
    }
    if ((detail==2 && p.y>0.17 && p.y<0.26) || detail==3)
        f.base*=0.80+0.20*cos(turn*tau*80);
    if (detail==2 && rad>1.16) {
        float2 plate=float2((turn-0.274)*tau*1.2,p.y-0.203);
        float2 box=abs(plate)-float2(0.39,0.071);
        float edge=length(max(box,0.0))+min(max(box.x,box.y),0.0);
        if (edge<0.008) {
            float lettering=makersMark(float2(23.5-plate.x*75,3.5-plate.y*75));
            float screw=stroke(length(abs(plate)-float2(0.356,0.0)),0.010,0.002);
            f.base=mix(float3(0.013,0.035,0.046),float3(0.81,0.53,0.23),
                       max(max(lettering,screw),smoothstep(-0.006,0.0,edge)));
            f.metal=0.56;
        }
    }
    if (material==8) {
        // Dark figured wood with circular brass inlays. Fade distant grain into the dome.
        float radius=length(point.xz);
        float ring=max(stroke(radius-1.46,0.003,0.005),stroke(radius-1.51,0.004,0.005));
        ring=max(ring,stroke(radius-2.65,0.004,0.008));
        ring=max(ring,stroke(divisions(turn,96),0.035,0.035)*step(2.52,radius)*step(radius,2.64));
        float curl=noise(float3(point.xz*0.75,1.3));
        float grain=noise(float3(point.x*15+2*curl,point.z*1.7,0.7));
        grain=mix(grain,0.5,smoothstep(2.4,8.0,radius));
        float3 wood=mix(float3(0.017,0.022,0.025),float3(0.037,0.031,0.028),grain);
        f.base=mix(wood,float3(0.32,0.225,0.104),ring*0.80);
    }
    normal=normalize(normal*float3x3(inv[0],inv[1],inv[2]));
    if (dot(normal,r.direction)>0) normal=-normal;
    return {point,normal,f,material==8};
}
]=]

source=source..[=[
float visibility(Scene scene,Table table,Surface s,float3 toLight) {
    intersector<triangle_data,instancing,world_space_data> shadow;
    shadow.accept_any_intersection(true);
    ray r(s.pos+s.n*0.0015,normalize(toLight),0.001,length(toLight)-0.003);
    return shadow.intersect(r,scene,0xff,table).type==intersection_type::none ? 1.0:0.0;
}
float3 illuminate(Surface s,float3 eye,float3 lamp,float3 radiance,float visible) {
    float3 l=normalize(lamp-s.pos), v=normalize(eye-s.pos), h=normalize(l+v);
    float nl=saturate(dot(s.n,l)), nh=saturate(dot(s.n,h)), vh=saturate(dot(v,h));
    float3 spec=mix(float3(0.045),s.f.base,s.f.metal);
    spec+=(1-spec)*pow(1-vh,5.0);
    float power=mix(160.0,12.0,s.f.rough);
    float3 diffuse=s.f.base*(1-0.8*s.f.metal);
    return visible*nl*radiance*(diffuse+spec*((power+2)*0.065)*pow(nh,power));
}
float3 shade(Scene scene,Table table,Surface s,float3 eye,float2 sampleOffset) {
    float3 key=float3(-3.2,5.7,3.8)+float3(sampleOffset.x,0,sampleOffset.y)*1.25;
    float3 rim=float3(3.2,3.5,-2.5)+float3(0,sampleOffset.y,sampleOffset.x)*0.82;
    float keyShadow=dot(s.n,key-s.pos)>0 ? visibility(scene,table,s,key-s.pos):0;
    float rimShadow=dot(s.n,rim-s.pos)>0 ? visibility(scene,table,s,rim-s.pos):0;
    float3 col=s.f.base*(0.105+0.15*saturate(s.n.y))*(1-s.f.metal*0.42);
    col+=illuminate(s,eye,key,float3(1.70,1.44,1.11),keyShadow);
    return col+illuminate(s,eye,rim,float3(0.62,0.96,1.27),rimShadow);
}
float3 imageRay(Scene scene,Table table,Tex profiles,Tex labels,ray camera,float2 sampleOffset) {
    intersector<triangle_data,instancing,world_space_data> trace;
    auto first=trace.intersect(camera,scene,0xff,table);
    if (first.type==intersection_type::none) return sky(camera.direction);
    Surface s=surface(first,camera,profiles,labels);
    float3 col=shade(scene,table,s,camera.origin,sampleOffset);
    // Sample a finite specular lobe. The nearly grazing floor reflections blur
    // with distance while nearby inscriptions and neighboring wheels stay legible.
    float3 reflected=reflect(camera.direction,s.n);
    float3 tangent=normalize(cross(abs(reflected.y)<0.9 ? float3(0,1,0):float3(1,0,0),reflected));
    float spread=s.f.rough*s.f.rough*(s.tableTop ? 2.4:1.6);
    float3 dir=normalize(reflected+spread*(sampleOffset.x*tangent+sampleOffset.y*cross(reflected,tangent)));
    if (dot(dir,s.n)<0.001) dir=reflected;
    ray secondary(s.pos+s.n*0.0015,dir,0.001,20);
    auto second=trace.intersect(secondary,scene,0xff,table);
    float3 mirror=studio(dir);
    if (second.type!=intersection_type::none) {
        Surface other=surface(second,secondary,profiles,labels);
        mirror=shade(scene,table,other,s.pos,-sampleOffset);
        mirror+=studio(reflect(dir,other.n))*mix(float3(0.045),other.f.base,other.f.metal)*0.65;
        if (other.tableTop) mirror=mix(mirror,studio(dir),smoothstep(3.0,12.0,length(other.pos.xz)));
    }
    float grazing=pow(1-saturate(dot(-camera.direction,s.n)),5.0);
    float3 weight=mix(float3(0.045),s.f.base,s.f.metal);
    float specularStrength=s.tableTop ? 0.46*exp(-0.15*length(s.pos.xz)):0.82;
    col+=mirror*(weight+(1-weight)*grazing)*specularStrength;
    float haze=smoothstep(4.5,15.0,length(s.pos.xz));
    return mix(col,sky(camera.direction),haze);
}
// The count and sample history advance on the same command buffer as the trace.
// A discarded live frame therefore cannot leave a sample from the wrong pose.
kernel void schedule(constant View& view [[buffer(0)]],device Work& state [[buffer(1)]],
                     device uint2& groups [[buffer(2)]],texture2d<float,access::write> ordinal [[texture(0)]]) {
    uint n=all(state.view.orbit==view.orbit) && all(state.view.grid==view.grid) ? state.round:0;
    groups = n<40 ? (view.grid.xy+7u)/8u : uint2(0);
    state.view=view;
    state.round=min(n+1,40u);
    ordinal.write(float4(state.round),uint2(0));
}
kernel void meridian(Scene scene [[buffer(0)]], Table table [[buffer(1)]],constant View& v [[buffer(2)]],
                     Tex profiles [[texture(0)]],Tex labels [[texture(1)]],Tex ordinal [[texture(2)]],
                     texture2d<half,access::read> history [[texture(3)]],
                     texture2d<half,access::write> next [[texture(4)]],uint2 p [[thread_position_in_grid]]) {
    uint2 size=v.grid.xy;
    if (any(p>=size)) return;
    uint n=uint(ordinal.read(uint2(0)).r);
    float3 target=float3(0,as_type<float>(v.grid.w),0);
    float3 eye=target+v.orbit.z*float3(sin(v.orbit.x)*cos(v.orbit.y),sin(v.orbit.y),cos(v.orbit.x)*cos(v.orbit.y));
    float3 forward=normalize(target-eye),right=normalize(cross(forward,float3(0,1,0))),up=cross(right,forward);
    float2 rotation=float2(hash(float2(p)),hash(float2(p)+31));
    float3 sum=0;
    for (uint j=0;j<2;j++) {
        float seq=float((n-1)*2+j);
        float2 offset=fract(rotation+seq*float2(0.75487766,0.56984029));
        float2 uv=((float2(p)+offset)/float2(size)*2-1)*float2(float(size.x)/size.y,-1);
        // Keep the entire instrument in the opening view even in a narrow split pane.
        uv*=0.304*max(1.0,0.83*size.y/size.x);
        ray primary(eye,normalize(forward+uv.x*right+uv.y*up),0.001,100);
        sum+=imageRay(scene,table,profiles,labels,primary,fract(offset.yx+0.37*seq)-0.5);
    }
    float3 value=sum*0.5;
    if (n>1) value=mix(float3(history.read(p).rgb),value,1.0/float(n));
    next.write(half4(half3(value),1),p);
}
kernel void resolve(texture2d<half,access::read> next [[texture(0)]],
                    texture2d<half,access::write> history [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    history.write(next.read(p),p);
}
kernel void halation(texture2d<float,access::sample> hdr [[texture(0)]],texture2d<float,access::write> glow [[texture(1)]],
                     constant float4& region [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(coord::pixel,filter::linear,address::clamp_to_edge);
    float2 pixel=(float2(p)+0.5)*region.xy/region.zw;
    float3 sum=0;
    float weights=0;
    for (int y=-2;y<=2;y++) for (int x=-2;x<=2;x++) {
        float2 offset=float2(x,y);
        float3 c=hdr.sample(s,clamp(pixel+offset*4,0.5,region.xy-0.5)).rgb;
        float w=exp(-0.45*dot(offset,offset));
        sum+=w*max(c-1.10,0.0);
        weights+=w;
    }
    glow.write(float4(sum/weights,1),p);
}
struct Vertex { float4 position [[position]]; float2 uv; };
vertex Vertex fullScreen(uint i [[vertex_id]]) {
    constexpr float2 corners[]={float2(-1,-1),float2(3,-1),float2(-1,3)};
    return {float4(corners[i],0,1),corners[i]*float2(0.5,-0.5)+0.5};
}
fragment float4 photograph(Vertex v [[stage_in]],texture2d<float> hdr [[texture(0)]],
                           texture2d<float> glow [[texture(1)]],constant float4& region [[buffer(0)]]) {
    constexpr sampler s(coord::pixel,filter::linear,address::clamp_to_edge);
    float3 c=hdr.sample(s,clamp(v.uv*region.xy,0.5,region.xy-0.5)).rgb
             +0.14*glow.sample(s,clamp(v.uv*region.zw,0.5,region.zw-0.5)).rgb;
    float2 edge=v.uv-0.5;
    c*=1.08*(1-0.30*dot(edge,edge));
    float3 film=saturate((c*(2.51*c+0.03))/(c*(2.43*c+0.59)+0.14));
    return float4(pow(film,float3(1.0/2.2)),1);
}
]=]

local schedule=metal.makeComputePipelineState(source,"schedule")
local trace=metal.makeComputePipelineState(source,"meridian","ball")
local resolve=metal.makeComputePipelineState(source,"resolve")
local bloom=metal.makeComputePipelineState(source,"halation")
local display=metal.makeRenderPipelineState(source,"fullScreen","photograph")
local function buffer(bytes) return metal.makeComputeBuffer(string.rep("\0",bytes)) end
local count,state=buffer(8),buffer(48)
local function texture(w,h)
    return metal.makeTextureDescriptor{width=w,height=h,pixelFormat="rgba16Float",shaderWrite=true}
end
-- Both HDR textures have a fixed role. Only submitted GPU work advances history.
local ordinal,hdr,glow=texture(1,1),texture(1280,1024),texture(320,256)
local nextSample=texture(1280,1024)
local function expose(w,h,time,yaw,pitch,distance,still,focus)
    local budget=still and 1048576 or 524288
    local scale=math.min(1,math.sqrt(budget/(w*h)),1280/w,1024/h)
    w,h=math.max(1,math.floor(w*scale)),math.max(1,math.floor(h*scale))
    local gw,gh=(w+3)//4,(h+3)//4
    local region=string.pack("<ffff",w,h,gw,gh)
    metal.refitInstances(scene,(buildPose(time,false)))
    local view=string.pack("<ffffI4I4I4f",yaw,pitch,distance,time,w,h,0,focus)
    metal.compute(schedule,1,{[0]=view,[1]=state,[2]=count},{[0]=ordinal})
    metal.computeIndirect2D(trace,count,{(w+7)//8,(h+7)//8},{8,8},{[0]=scene,[2]=view},
        {[0]=profiles,[1]=finishes,[2]=ordinal,[3]=hdr,[4]=nextSample})
    metal.compute2D(resolve,w,h,{},{[0]=nextSample,[1]=hdr})
    metal.compute2D(bloom,gw,gh,{[0]=region},{[0]=hdr,[1]=glow})
    return function(e)
        e:setFragmentTexture(0,hdr)
        e:setFragmentTexture(1,glow)
        e:setFragmentBytes(0,region)
        e:drawPrimitives("triangle",0,3)
    end
end

local yaw,pitch,distance,focus
local time,lastTime,paused=0,nil,false
local dragX,dragY,dragWidth,dragHeight
local function frameSubject(angle,elevation,radius,centerY)
    yaw,pitch,distance,focus=angle,elevation,radius,centerY
    dragX=nil
end
local function fullInstrument() frameSubject(-0.30,0.25,7.15,1.48) end
fullInstrument()
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
local function animate(frame)
    local dt=lastTime and clamp(frame.elapsed-lastTime,0,0.1) or 0
    lastTime=frame.elapsed
    local input=frame.input
    if input and input.captured then
        if input.keys.pressed.space then paused=not paused end
        if input.buttons.down.left then
            if dragX and not input.buttons.pressed.left and dragWidth==frame.width and dragHeight==frame.height then
                yaw=yaw-(input.x-dragX)*3/frame.height
                pitch=clamp(pitch+(input.y-dragY)*2.5/frame.height,-0.08,1.10)
            end
            dragX,dragY,dragWidth,dragHeight=input.x,input.y,frame.width,frame.height
        else
            dragX=nil
        end
        distance=clamp(distance*math.exp(-0.027*input.scrollY),1.85,8.5)
    else
        dragX=nil
    end
    if not paused then time=time+dt end
    metal.present(display,expose(frame.width,frame.height,time,yaw,pitch,distance,paused,focus))
end
function render()
    return ui.vstack{spacing=8,
        ui.canvas{id="meridian",height=480,interactive=true,on_frame=animate},
        ui.hstack{spacing=8,
            ui.button{"Full instrument",id="instrument",on_tap=fullInstrument},
            ui.button{"Celestial globe",id="globe",on_tap=function() frameSubject(-0.53,0.18,3.8,1.94) end},
            ui.button{"Gear train",id="gears",on_tap=function() frameSubject(0.16,0.37,2.50,0.54) end}
        },
        ui.text{"Click and drag to orbit · Scroll to zoom · Space to pause or resume · Esc to release"}
    }
end

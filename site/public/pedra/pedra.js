// The Shizumi stone in brush strokes, in WebGL2 on a transparent background. It only draws when called: there is no animation loop.
// const p = criarPedra(canvas, dados)  →  p.desenhar({ giro, pintura, rolar, vento, partes, zoom, x, y }) · p.parar()
//   giro    degrees around the vertical axis: 0 = pose of the logo, 180 = back with 静み
//   pintura 0..1: how much of the painting has appeared (stone, face, moss, sand, in that order)
//   andar   moves only the stone sideways, rolling with it (1 = one radius) · rolar  extra degrees of tilt · vento  seconds, sways the grass
//   partes  { areia, musgo, pedra } turn each layer on or off
function criarPedra(canvas, dados) {
  const gl = canvas.getContext('webgl2', { alpha: true, premultipliedAlpha: true, antialias: false, depth: false, preserveDrawingBuffer: true });
  if (!gl) return null;
  const HF = gl.getExtension('EXT_color_buffer_float') || gl.getExtension('EXT_color_buffer_half_float');
  const VS = `#version 300 es
precision highp float; layout(location=0) in vec4 a0; layout(location=1) in vec4 a1; layout(location=2) in vec4 a2; layout(location=3) in vec4 a3; layout(location=4) in vec4 a4;
uniform mat3 uG, uCam; uniform float uPint, uVento, uAsp; uniform vec3 uTela; uniform int uPedra; uniform float uAndar;
out vec2 vUV; flat out vec4 vSem; flat out vec3 vCor; out float vA;
float h1(float n){ return fract(sin(n*127.1)*43758.5453); }
vec3 rampa(float t){ vec3 a=vec3(.235,.215,.205),b=vec3(.425,.42,.44),c=vec3(.615,.585,.535),d=vec3(.80,.775,.71),e=vec3(.955,.935,.875); return t<.25?mix(a,b,t/.25):t<.55?mix(b,c,(t-.25)/.3):t<.8?mix(c,d,(t-.55)/.25):mix(d,e,(t-.8)/.2); }
vec3 verde(float t){ vec3 a=vec3(.20,.225,.125),b=vec3(.365,.42,.205),c=vec3(.576,.627,.31),d=vec3(.765,.795,.52); return t<.35?mix(a,b,t/.35):t<.7?mix(b,c,(t-.35)/.35):mix(c,d,(t-.7)/.3); }
void main(){
  vec3 p=a0.xyz/1e4, n=normalize(a1.xyz), d=normalize(a2.xyz); float len=a0.w/1e4, wid=a3.x/255.*.3, bend=a1.w/127., var=a2.w/127., t0=a3.z/255., ao=a3.w/255., sem=a4.x; int m=int(a3.y+.5);
  if(uPedra==1){ p=uG*p+vec3(uAndar,0.,0.); n=uG*n; d=uG*d; }
  vec3 cam=vec3(0.,-7.2,.95), v=normalize(cam-p); float f=dot(n,v); if(uPedra==0) f=1.; else if(a4.y>.5) f=dot(uG*vec3(0.,sign(a0.y),0.),v); // the relief fades with the face it is on
  float k=clamp((uPint*1.09-t0)/.09,0.,1.); k=1.-(1.-k)*(1.-k);
  int i=gl_VertexID; float u=float(i/2)/8., s=float(i%2)*2.-1.; vec3 q=cross(n,d); float uu=(u-.5);
  if(m==1&&n.y<-.75){ p.x+=.05*sin(uVento*1.6+p.x*4.)*u*len*3.; }
  vec3 P=p+d*(uu*k-(1.-k)*.5)*len+q*(bend*len*(.33-4.*uu*uu)+s*wid*.5*smoothstep(a4.y>.5?.12:-.02,a4.y>.5?.30:.16,f)*smoothstep(0.,.25,k));
  // fixed light, high and to the left; shadow leans to blue, and the moss gives green back below
  vec3 L=normalize(vec3(-.46,-.66,.60)); float lit=max(dot(n,L),0.), t;
  bool seixo=m==4; if(m==0||seixo){ t=.17+.50*lit+.13*max(n.z,0.)+.13*max(-n.y,0.)+.06*var; if(!seixo) t-=.13*smoothstep(-.1,-.95,p.z)*(1.-.5*lit); t*=1.-.70*ao; vCor=rampa(clamp(t,0.,1.)); float fr=smoothstep(.62,.25,t); vCor=mix(vCor,vCor*vec3(.96,.985,1.07),fr*step(.35,h1(sem))); vCor=mix(vCor,vCor*vec3(1.05,1.,.92),step(.6,h1(sem+3.))*.8); if(!seixo) vCor=mix(vCor,vCor*vec3(.93,1.04,.74),.7*smoothstep(-.45,-.95,p.z)); }
  else if(m==1){ t=.38+.42*lit+.16*var; t*=1.-.62*ao; vCor=verde(clamp(t,0.,1.)); vCor=mix(vCor,vCor*vec3(1.08,1.,.85),h1(sem)); }
  else if(m==2) vCor=mix(vec3(.895,.865,.79),vec3(.935,.91,.85),h1(sem));
  else vCor=mix(vec3(.74,.70,.635),vec3(.80,.765,.70),h1(sem));
  vec3 c=uCam*(P-cam); float z=7.2/-c.z; vec2 e=c.xy*z*uTela.z+uTela.xy; gl_Position=vec4(e.x/uAsp,e.y,0.,1.);
  vUV=vec2(u,s); vSem=vec4(sem,m==2||m==3?.5:m==1?.95:.8,len/max(wid,1e-4),wid); vA=(m==2||m==3?.85:1.)*smoothstep(0.,.12,k)*step(.0,f);
}`;
  // bristle: grooves along the stroke, dry tip and paint pushed to the edges
  const FS = `#version 300 es
precision highp float; in vec2 vUV; flat in vec4 vSem; flat in vec3 vCor; in float vA; uniform sampler2D uCerda; layout(location=0) out vec4 cor; layout(location=1) out vec4 alt;
void main(){
  if(vA<.004) discard; float s=vSem.x/256., u=vUV.x, v=vUV.y, asp=vSem.z; vec4 b=texture(uCerda,vec2(u*asp*.045+s*7.3,v*.23+s*3.7)), b2=texture(uCerda,vec2(u*asp*.012+s*2.1,v*.11+s*5.9));
  float ponta=min(.42,1.1/asp), e0=u/ponta, e1=(1.-u)/ponta, lar=1.-.16*b2.g, corpo=min(min(e0*1.5,1.),min(e1*1.05,1.)), raio=lar*sqrt(clamp(corpo*(2.-corpo),0.,1.)), fw=fwidth(v)*1.1+.02, al=smoothstep(raio+fw,raio-fw,abs(v)+.10*(b.r-.5));
  al*=mix(1.,smoothstep(.0,.55,e1*.62+b.r*.75-.12),.9)*vA; if(al<.004) discard;
  float borda=smoothstep(.45,.95,abs(v)/max(raio,.05)), h=(.42+.62*(b.r-.5)+.30*(b.g-.5)+.26*borda*(1.-borda*.4)+.16*smoothstep(.75,1.,u))*vSem.y;
  cor=vec4(vCor*(1.+.13*(b2.r-.5)+.09*(b.r-.5))*al,al); alt=vec4(h*al*clamp(vSem.w*14.,.3,1.),0.,0.,al);
}`;
  const VSQ = `#version 300 es
out vec2 uv; void main(){ vec2 p=vec2((gl_VertexID<<1)&2,gl_VertexID&2); uv=p; gl_Position=vec4(p*2.-1.,0.,1.); }`;
  const FSL = `#version 300 es
precision highp float; in vec2 uv; uniform sampler2D A,B; uniform vec2 uT; out vec4 o; float H(vec2 p){ return texture(B,p).r; }
void main(){ vec2 e=1./uT; vec2 g=vec2(H(uv+vec2(e.x,0.))-H(uv-vec2(e.x,0.)),H(uv+vec2(0.,e.y))-H(uv-vec2(0.,e.y))), g2=vec2(H(uv+vec2(e.x*3.,0.))-H(uv-vec2(e.x*3.,0.)),H(uv+vec2(0.,e.y*3.))-H(uv-vec2(0.,e.y*3.)));
  vec4 c=texture(A,uv); vec3 n=normalize(vec3(-(g*.95+g2*.4)*clamp(uT.y/900.,.5,1.6)*c.a,1.)), L=normalize(vec3(-.62,.66,.85)); float q=normalize(L+vec3(0,0,1)).z, br=pow(max(dot(n,normalize(L+vec3(0,0,1))),0.),42.)-.55*pow(q,42.);
  vec3 k=c.rgb*mix(1.,dot(n,L)/L.z,.5)+c.a*vec3(1.,.97,.9)*br*.05; o=vec4(clamp(k,vec3(0.),vec3(c.a)),c.a); }`;
  const prog = (vs, fs) => { const p = gl.createProgram(); for (const [t, s] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) { const h = gl.createShader(t); gl.shaderSource(h, s); gl.compileShader(h); if (!gl.getShaderParameter(h, gl.COMPILE_STATUS)) throw Error(gl.getShaderInfoLog(h)); gl.attachShader(p, h); } gl.linkProgram(p); if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(p)); return new Proxy({}, { get: (c, n) => n === 'p' ? p : (c[n] ??= gl.getUniformLocation(p, n)) }); };
  let T, Z, cerda, vaos, vazio, W = 0, H = 0, alvo = null, ultimo = {};
  function montar() {
    T = prog(VS, FS); Z = prog(VSQ, FSL); W = 0; alvo = null;
    const bin = Uint8Array.from(atob(dados.dados), c => c.charCodeAt(0)); gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ARRAY_BUFFER, bin, gl.STATIC_DRAW);
    let o = 0; vaos = dados.n.map(n => { const v = gl.createVertexArray(); gl.bindVertexArray(v); [[4, gl.SHORT, 0], [4, gl.BYTE, 8], [4, gl.BYTE, 12], [4, gl.UNSIGNED_BYTE, 16], [4, gl.UNSIGNED_BYTE, 20]].forEach(([k, t, b], i) => { gl.enableVertexAttribArray(i); gl.vertexAttribPointer(i, k, t, false, 24, o + b); gl.vertexAttribDivisor(i, 1); }); o += n * 24; return [v, n]; }); vazio = gl.createVertexArray();
    const w = 256, d = new Uint8Array(w * w * 4); let s = 5; const rn = () => (s = (s * 16807) % 2147483647) / 2147483647, linha = (n, k) => { const g = Array.from({ length: n * k }, rn), f = t => t * t * (3 - 2 * t); return (x, y) => { const X = x / w * k, Y = y / w * n, i = Math.floor(X), j = Math.floor(Y), u = f(X - i), v = f(Y - j), G = (a, b) => g[(b % n) * k + a % k]; return (G(i, j) * (1 - u) + G(i + 1, j) * u) * (1 - v) + (G(i, j + 1) * (1 - u) + G(i + 1, j + 1) * u) * v; }; }, a = linha(128, 6), b = linha(48, 5), c = linha(20, 9);
    for (let y = 0; y < w; y++) for (let x = 0; x < w; x++) { const k = (y * w + x) * 4; d[k] = 255 * (.5 * a(x, y) + .5 * b(x, y)); d[k + 1] = 255 * c(x, y); }
    cerda = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, cerda); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, w, 0, gl.RGBA, gl.UNSIGNED_BYTE, d); gl.generateMipmap(gl.TEXTURE_2D); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
  }
  function medir() {
    const cw = canvas.clientWidth || canvas.width, ch = canvas.clientHeight || canvas.height, k = Math.min(devicePixelRatio || 1, 2, Math.sqrt(2.6e6 / Math.max(1, cw * ch))), w = Math.max(1, Math.round(cw * k)), h = Math.max(1, Math.round(ch * k)); if (w === W && h === H) return; W = canvas.width = w; H = canvas.height = h;
    if (alvo) { alvo.t.forEach(t => gl.deleteTexture(t)); gl.deleteFramebuffer(alvo.f); }
    const t = [gl.RGBA8, HF ? gl.RGBA16F : gl.RGBA8].map(f => { const t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, t); gl.texStorage2D(gl.TEXTURE_2D, 1, f, W, H); for (const [a, b] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, a, b); return t; }), f = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER, f); t.forEach((x, i) => gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + i, gl.TEXTURE_2D, x, 0)); gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]); alvo = { t, f };
  }
  const rad = g => g * Math.PI / 180, mul = (a, b) => { const r = []; for (let c = 0; c < 3; c++) for (let l = 0; l < 3; l++) r.push(a[l] * b[c * 3] + a[3 + l] * b[c * 3 + 1] + a[6 + l] * b[c * 3 + 2]); return r; }; // by columns
  const rz = a => [Math.cos(a), Math.sin(a), 0, -Math.sin(a), Math.cos(a), 0, 0, 0, 1], ry = a => [Math.cos(a), 0, -Math.sin(a), 0, 1, 0, Math.sin(a), 0, Math.cos(a)];
  function desenhar(e) {
    ultimo = e = { giro: 0, pintura: 1, rolar: 0, andar: 0, vento: 0, zoom: 1, x: 0, y: 0, ...ultimo, ...e }; if (gl.isContextLost()) return; medir();
    const parte = { areia: true, musgo: true, pedra: true, ...e.partes }, g = rad(e.giro), frente = Math.max(0, Math.cos(g));
    // the pose of the logo looks 30° to the right and tilts 12°; from behind the stone is straight, so the kanji reads well
    const G = mul(rz(g + rad(30) * (.5 + .5 * Math.cos(g))), ry(rad(-12 * frente + e.rolar + e.andar / .98 * 180 / Math.PI))), a = rad(-7.5), cam = [1, 0, 0, 0, Math.sin(-a), -Math.cos(a), 0, Math.cos(a), Math.sin(-a)];
    gl.bindFramebuffer(gl.FRAMEBUFFER, alvo.f); gl.viewport(0, 0, W, H); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.useProgram(T.p); gl.uniformMatrix3fv(T.uG, false, G); gl.uniformMatrix3fv(T.uCam, false, cam); gl.uniform1f(T.uAndar, e.andar); gl.uniform1f(T.uPint, e.pintura); gl.uniform1f(T.uVento, e.vento); gl.uniform1f(T.uAsp, W / H); gl.uniform3f(T.uTela, e.x, e.y + .06 * e.zoom, .58 * e.zoom * Math.min(1, W / H / 1.45)); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, cerda); gl.uniform1i(T.uCerda, 0);
    [parte.areia, parte.musgo, parte.pedra, parte.musgo].forEach((ok, i) => { if (!ok) return; gl.uniform1i(T.uPedra, i === 2 ? 1 : 0); gl.bindVertexArray(vaos[i][0]); gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 18, vaos[i][1]); });
    gl.disable(gl.BLEND); gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.useProgram(Z.p); [['A', 0], ['B', 1]].forEach(([n, i]) => { gl.activeTexture(gl.TEXTURE0 + i); gl.bindTexture(gl.TEXTURE_2D, alvo.t[i]); gl.uniform1i(Z[n], i); }); gl.uniform2f(Z.uT, W, H); gl.bindVertexArray(vazio); gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  montar(); canvas.addEventListener('webglcontextlost', e => e.preventDefault()); canvas.addEventListener('webglcontextrestored', () => { montar(); desenhar({}); });
  const ro = new ResizeObserver(() => desenhar({})); ro.observe(canvas);
  return { desenhar, parar() { ro.disconnect(); } };
}

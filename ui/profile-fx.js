/* Эффекты профиля ЛУПИК: баннер и аватарка. Восемь штук: четыре стихии и четыре «обычных».
   Всё считается кодом, картинок нет. Один круг длится 8 секунд (фаза u от 0 до 1) и сам зацикливается,
   поэтому анимацию можно записать кадрами и показывать по кругу (так она попадает на Touch Bar).
   Внутри круга у каждой стихии есть «сила» E от 0 до 1: огонь, мороз, кислота, буря и молнии то накрывают баннер полностью,
   то слабеют и пропадают совсем, потом возвращаются. Быстрые движения (мерцание, шум) идут 4 раза за круг (фаза uf).
   Огонь, дым, пыль, лёд и кислота считаются по пикселям на уменьшенной картинке с шумом, который сам повторяется за круг. */
var PFX=(function(){
  var TAU=Math.PI*2,PER=8,LOOPS=4,FR=480,HOLD=false;
  function rng(seed){var a=seed>>>0;return function(){a=(a+0x6D2B79F5)>>>0;var t=a;t=Math.imul(t^(t>>>15),t|1);t^=t+Math.imul(t^(t>>>7),t|61);return((t^(t>>>14))>>>0)/4294967296}}
  function clamp(v,a,b){return v<a?a:(v>b?b:v)}
  function sm(a,b,x){var t=(x-a)/(b-a);t=t<0?0:(t>1?1:t);return t*t*(3-2*t)}
  function lerp(a,b,t){return a+(b-a)*t}
  function fr(x){return x-Math.floor(x)}
  function parse(h){h=String(h||'').replace('#','');if(h.length===3)h=h.charAt(0)+h.charAt(0)+h.charAt(1)+h.charAt(1)+h.charAt(2)+h.charAt(2);var n=parseInt(h,16);if(isNaN(n)||h.length!==6)return [154,107,255];return [(n>>16)&255,(n>>8)&255,n&255]}
  function hash(a,b,c){var h=Math.imul(a|0,374761393)+Math.imul(b|0,668265263)+Math.imul(c|0,2147483647);h=Math.imul(h^(h>>>13),1274126177);return((h^(h>>>16))>>>0)/4294967296}
  /* сила стихии по кругу: список [момент, сила], между ними плавно; в окошках выбора всегда максимум */
  function env(u,K){
    if(HOLD)return 1;
    u=fr(u);var n=K.length,i;
    for(i=0;i<n;i++)if(u<K[i][0])break;
    var p=K[(i-1+n)%n],q=K[i%n],pt=p[0],qt=q[0];
    if(i===0)pt-=1;if(i===n)qt+=1;
    var t=(u-pt)/(qt-pt);t=t*t*(3-2*t);
    return p[1]+(q[1]-p[1])*t;
  }

  /* ───── шум: значения на решётке 64×64, по нужной оси повторяется ровно за целое число клеток ───── */
  var LN=64,LAT=new Float32Array(LN*LN);
  (function(){var r=rng(20261215);for(var i=0;i<LAT.length;i++)LAT[i]=r()})();
  function vn(x,y,px,py){
    var ix=Math.floor(x),iy=Math.floor(y),fx=x-ix,fy=y-iy;
    fx=fx*fx*(3-2*fx);fy=fy*fy*(3-2*fy);
    var x0=((ix%px)+px)%px,x1=(x0+1)%px,y0=((iy%py)+py)%py,y1=(y0+1)%py;
    var a=LAT[y0*LN+x0],b=LAT[y0*LN+x1],c=LAT[y1*LN+x0],d=LAT[y1*LN+x1];
    return a+(b-a)*fx+(c-a)*fy+(a-b-c+d)*fx*fy;
  }
  /* шум, который за быстрый круг уезжает вверх (или вниз) ровно на целый период: мелкие детали едут быстрее крупных */
  function fbmY(x,y,u,oct,py0,dir){
    var s=0,a=.5,f=1,tot=0,o,py;
    for(o=0;o<oct;o++){
      py=py0*f;if(py>LN)py=LN;
      s+=a*vn(x*f+o*7.31,y*f+dir*u*py*(o===0?1:(o<3?2:3)),LN,py);tot+=a;a*=.5;f*=2;
    }
    return s/tot;
  }
  function fbmX(x,y,u,oct,px0,dir){
    var s=0,a=.5,f=1,tot=0,o,px;
    for(o=0;o<oct;o++){
      px=px0*f;if(px>LN)px=LN;
      s+=a*vn(x*f+dir*u*px*(o===0?1:(o<3?2:3)),y*f+o*5.17,px,LN);tot+=a;a*=.5;f*=2;
    }
    return s/tot;
  }
  function fbmS(x,y,oct){var s=0,a=.5,f=1,tot=0,o;for(o=0;o<oct;o++){s+=a*vn(x*f+o*3.1,y*f+o*1.7,LN,LN);tot+=a;a*=.5;f*=2}return s/tot}

  /* ───── уменьшенная картинка: считаем по пикселям на ней, потом растягиваем ─────
     У каждого эффекта свои буферы (по имени tag), по три штуки по очереди: общий буфер на всех давал «чужую» картинку в соседних окошках */
  var LR={};
  function lres(w,h,k,tag){
    var lw=Math.max(8,Math.round(w/k)),lh=Math.max(8,Math.round(h/k)),key=tag+'|'+lw+'x'+lh,P=LR[key],n;
    if(!P){
      P=LR[key]={i:0,a:[]};
      for(n=0;n<3;n++){var cv=document.createElement('canvas');cv.width=lw;cv.height=lh;var cx=cv.getContext('2d');P.a.push({cv:cv,cx:cx,im:cx.createImageData(lw,lh)})}
    }
    P.i=(P.i+1)%3;var L=P.a[P.i];L.lw=lw;L.lh=lh;L.sx=w/lw;L.sy=h/lh;L.im.data.fill(0);return L;
  }
  function put(c,L,w,h,mode){
    L.cx.putImageData(L.im,0,0);c.save();c.imageSmoothingEnabled=true;try{c.imageSmoothingQuality='high'}catch(e){}
    if(mode)c.globalCompositeOperation=mode;c.drawImage(L.cv,0,0,w,h);c.restore();
  }
  /* форма: прямоугольник (баннер) или круг (аватарка) */
  function shp(w,h,d){return d?{circ:1,cx:w/2,cy:h/2,r:d/2,w:w,h:h}:{circ:0,w:w,h:h,r:h/2,cx:w/2,cy:h/2}}
  /* аватарка у нас не круг, а «сквиркл»: квадрат со скруглением в 30% стороны (как --sq в интерфейсе) */
  function sqPath(c,cx,cy,r){var x=cx-r,y=cy-r,w=2*r,k=w*.3;c.beginPath();c.moveTo(x+k,y);c.arcTo(x+w,y,x+w,y+w,k);c.arcTo(x+w,y+w,x,y+w,k);c.arcTo(x,y+w,x,y,k);c.arcTo(x,y,x+w,y,k);c.closePath()}
  function sdist(s,x,y){
    if(!s.circ)return -Math.min(x,s.w-x,y,s.h-y);
    var k=s.r*.6,qx=Math.abs(x-s.cx)-(s.r-k),qy=Math.abs(y-s.cy)-(s.r-k),mx=Math.max(qx,0),my=Math.max(qy,0);
    return Math.sqrt(mx*mx+my*my)+Math.min(Math.max(qx,qy),0)-k;
  }
  function clipShape(c,s,grow){if(s.circ){sqPath(c,s.cx,s.cy,s.r+(grow||0));c.clip()}}
  function glow(c,x,y,r,rgb,a){
    if(r<=0||a<=0)return;
    var g=c.createRadialGradient(x,y,0,x,y,r);g.addColorStop(0,'rgba('+rgb+','+a+')');g.addColorStop(.4,'rgba('+rgb+','+a*.4+')');g.addColorStop(1,'rgba('+rgb+',0)');
    c.fillStyle=g;c.fillRect(x-r,y-r,r*2,r*2);
  }

  /* ═════════ ОГОНЬ: баннер выгорает целиком, потом пламя оседает, гаснет и разгорается снова ═════════ */
  var KFIRE=[[0,.7],[.1,1],[.34,1],[.5,.42],[.62,.04],[.74,0],[.84,.22],[.93,.95]];
  var FP=null;
  function firePal(){
    if(FP)return FP;FP=new Uint8ClampedArray(256*4);
    var st=[[0,0,0,0,0],[.10,60,6,0,0],[.24,150,22,0,.5],[.42,240,70,6,.86],[.62,255,140,25,.96],[.82,255,215,90,1],[1,255,250,200,1]],i,k,t,a,b;
    for(i=0;i<256;i++){
      t=i/255;for(k=0;k<st.length-1;k++)if(t<=st[k+1][0])break;
      a=st[k];b=st[Math.min(k+1,st.length-1)];var q=b[0]>a[0]?(t-a[0])/(b[0]-a[0]):0;
      FP[i*4]=lerp(a[1],b[1],q);FP[i*4+1]=lerp(a[2],b[2],q);FP[i*4+2]=lerp(a[3],b[3],q);FP[i*4+3]=lerp(a[4],b[4],q)*255;
    }
    return FP;
  }
  function fxFire(c,w,h,u,col,base,d){
    var E=env(u,KFIRE),uf=fr(u*LOOPS);if(E<.012)return;
    var s=shp(w,h,d),L=lres(w,h,d?2:3,'fire'),dt=L.im.data,pal=firePal(),i,j,k=0,Eo=Math.min(1,E*1.25);
    var flick=.92+.08*Math.sin(TAU*uf*3+1);
    /* обгорание: баннер темнеет, у основания сильнее */
    c.save();clipShape(c,s,0);
    var ch=sm(0,.9,E)*(s.circ?.34:.7);
    if(s.circ){c.fillStyle='rgba(14,7,3,'+ch+')';sqPath(c,s.cx,s.cy,s.r);c.fill()}
    else{var cg=c.createLinearGradient(0,0,0,h);cg.addColorStop(0,'rgba(14,7,3,'+ch*.5+')');cg.addColorStop(1,'rgba(10,4,1,'+ch+')');c.fillStyle=cg;c.fillRect(0,0,w,h)}
    c.restore();
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy,heat;
        if(!s.circ){
          var g=(h-y)/h,side=Math.exp(-Math.min(x,w-x)/h*4.5)*.5;
          var n=fbmY(x/h*2.6,y/h*1.8,uf,4,4,1);
          var gh=(fbmS(x/h*.8+3,.5,2)-.5)*.5;
          var front=E*1.62,reach=clamp((front-g*(1.15-gh)+side*.3*E)/.5,0,1),t=clamp((n-.3)*2.3,0,1);
          heat=reach*(t*.74+.05)+reach*reach*.1*t-(1-reach)*.1;
        }else{
          var sd=sdist(s,x,y),o=sd/s.r,up=clamp((s.cy-y)/(s.r*1.5)+.62,.2,1);
          var n2=fbmY((x-s.cx)/s.r*1.7+3,y/s.r*1.5,uf,4,4,1);
          if(sd>=0)heat=((n2*1.35+.12)*(1-sm(0,.5*up*Eo,o))*1.1-.1)*Eo;
          else heat=((n2*1.1+.2)*(1-sm(0,.16+.6*E,-o))*.85-.05)*Eo;
        }
        heat=clamp(heat*flick,0,.95);
        var pi=(heat*255)|0;
        dt[k]=pal[pi*4];dt[k+1]=pal[pi*4+1];dt[k+2]=pal[pi*4+2];dt[k+3]=pal[pi*4+3];
      }
    }
    c.save();clipShape(c,s,s.circ?s.r*.9:0);
    put(c,L,w,h);
    /* тёплое свечение у основания */
    c.globalCompositeOperation='lighter';
    if(!s.circ){var gg=c.createLinearGradient(0,h,0,h*.2);gg.addColorStop(0,'rgba(255,110,20,'+.34*flick*Eo+')');gg.addColorStop(1,'rgba(255,60,0,0)');c.fillStyle=gg;c.fillRect(0,0,w,h)}
    else{glow(c,s.cx,s.cy+s.r*.2,s.r*1.5,'255,90,10',.18*flick*Eo)}
    c.restore();
    /* угли тлеют, пока пламя оседает, и искры уходят вверх */
    var r=rng(41),n,sc=h/90+.4;
    c.save();c.globalCompositeOperation='lighter';
    for(n=0;n<(s.circ?9:20);n++){
      var ex0=s.circ?s.cx+(r()*2-1)*s.r*.8:r()*w,ey0=s.circ?s.cy+(r()*2-1)*s.r*.8:h*(.45+.5*r()),tw=.5+.5*Math.sin(TAU*(uf*2+r())),al=tw*clamp(E*1.5,0,1)*.55;
      if(s.circ&&sdist(s,ex0,ey0)>-s.r*.1)continue;
      glow(c,ex0,ey0,3*sc,'255,120,30',al*.6);c.fillStyle='rgba(255,200,110,'+al+')';c.beginPath();c.arc(ex0,ey0,.7*sc,0,TAU);c.fill();
    }
    r=rng(43);
    for(n=0;n<(s.circ?14:22);n++){
      var kx=1+(n%2),ph=r(),p=(uf*kx+ph)%1,ex,ey,sway=Math.sin(TAU*(uf*kx+ph)*2+n)*h*.03,gate=r();
      if(!s.circ){ex=r()*w+sway;ey=h*1.02-p*h*1.12;r()}
      else{var ang=r()*TAU;ex=s.cx+Math.cos(ang)*s.r*(.9+.2*r())+sway;ey=s.cy+Math.sin(ang)*s.r*.9-p*s.r*1.25}
      if(gate>Eo+.05)continue;
      var al2=(1-p)*(.6+.4*Math.sin(TAU*uf*5+n)),rad=(.9+r()*1.2)*(h/90+.4);
      glow(c,ex,ey,rad*3.4,'255,150,40',al2*.55);
      c.fillStyle='rgba(255,236,170,'+al2+')';c.beginPath();c.arc(ex,ey,rad*.7,0,TAU);c.fill();
    }
    c.restore();
  }

  /* ═════════ ЗАМОРОЗКА: лёд растёт от краёв и затягивает всё, потом тает ═════════ */
  var KFROST=[[0,.5],[.12,1],[.38,1],[.52,.5],[.64,.05],[.74,0],[.82,.3],[.92,.9]];
  function lsize(w,h,k){return {lw:Math.max(8,Math.round(w/k)),lh:Math.max(8,Math.round(h/k))}}
  var FRC={};
  function frostData(w,h,d){
    var key=w+'x'+h+'x'+(d||0),F=FRC[key];if(F)return F;
    var s=shp(w,h,d),Z=lsize(w,h,2),lw=Z.lw,lh=Z.lh,sx=w/lw,sy=h/lh,N=lw*lh,dp=new Float32Array(N),q=new Float32Array(N),rd=new Float32Array(N),fn=new Float32Array(N),mk=0,i,j;
    for(j=0;j<lh;j++)for(i=0;i<lw;i++,mk++){
      var x=(i+.5)*sx,y=(j+.5)*sy,sd=sdist(s,x,y);dp[mk]=-sd;
      var wx=x/h*3,wy=y/h*3;
      q[mk]=fbmS(wx+fbmS(wx*.5,wy*.5,2)*1.4,wy+fbmS(wx*.5+9,wy*.5,2)*1.4,4);
      /* иней растёт пальцами от края внутрь: рисунок вытянут поперёк края, плюс мелкие «перья» */
      var tn,dd=-sd;
      if(s.circ)tn=Math.atan2(y-s.cy,x-s.cx)*s.r;
      else{var mnE=Math.min(x,w-x,y,h-y);tn=(mnE===x||mnE===w-x)?y:x}
      var wp=fbmS(tn/h*3.2,dd/h*2.4,2)*2.6;
      var f1=Math.pow(1-Math.abs(2*fbmS(tn/h*15+wp+dd/h*5.5,dd/h*2.1+3,4)-1),3.4),f2=Math.pow(1-Math.abs(2*fbmS(tn/h*11-wp*.7-dd/h*4.5+9,dd/h*2.4+7,4)-1),3.4),r2=Math.pow(1-Math.abs(2*fbmS(wx*5.6+11,wy*5.6+3,3)-1),3);
      rd[mk]=clamp(Math.max(f1,f2)*.9+r2*.4,0,1);
      fn[mk]=fbmS(wx*13+2,wy*13+7,2);
    }
    var r=rng(515),sp=[],n;
    for(n=0;n<34;n++)sp.push([r()*w,r()*h,r()]);
    F=FRC[key]={dp:dp,q:q,rd:rd,fn:fn,sp:sp,s:s,lw:lw,lh:lh,sx:sx,sy:sy,Tm:(s.circ?s.r*1.05:h*.74)};
    return F;
  }
  function frCover(F,k,P){return clamp((P*F.Tm*(.72+.6*F.q[k])-F.dp[k])/(F.Tm*.3),0,1)}
  function fxFrost(c,w,h,u,col,base,d){
    var E=env(u,KFROST),uf=fr(u*LOOPS);if(E<.01)return;
    var F=frostData(w,h,d),s=F.s,L=lres(w,h,2,'frost'),dt=L.im.data,P=E*1.25,k=0,m=0,i,j;
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4,m++){
        if(F.dp[m]<0)continue;
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy,cov=frCover(F,m,P),rg=F.rd[m],fnv=F.fn[m];
        var edge=1-sm(0,F.Tm*.55,F.dp[m]),body=cov*(.1+.15*fnv+.24*edge),ridge=cov*Math.pow(rg,1.1)*(.5+.3*edge);
        var vg=(.04+.17*(1-sm(0,F.Tm*.35,F.dp[m])))*Math.min(1,E*1.4);
        var mn=fbmX(x/h*1.6,y/h*1.2,uf,3,4,1),mist=sm(.45,.8,mn)*.17*Math.min(1,E*1.4);
        var a0=clamp(body+vg+mist,0,.9),t0=clamp(cov*.8+fnv*.2,0,1);
        var cr=lerp(140,200,t0),cg=lerp(190,228,t0),cb=lerp(232,248,t0);
        var A=ridge+a0*(1-ridge);
        dt[k]=(248*ridge+cr*a0*(1-ridge))/Math.max(.001,A);dt[k+1]=(252*ridge+cg*a0*(1-ridge))/Math.max(.001,A);dt[k+2]=(255*ridge+cb*a0*(1-ridge))/Math.max(.001,A);
        dt[k+3]=clamp(A,0,1)*255;
      }
    }
    c.save();clipShape(c,s,0);put(c,L,w,h);c.restore();
    /* искорки на льду: точки, которые вспыхивают по очереди (без крестиков) */
    c.save();clipShape(c,s,0);c.globalCompositeOperation='lighter';
    var sc=h/100+.45,n;
    for(n=0;n<F.sp.length;n++){
      var S=F.sp[n],ix=Math.min(F.lw-1,Math.floor(S[0]/F.sx)),iy=Math.min(F.lh-1,Math.floor(S[1]/F.sy)),kk=iy*F.lw+ix;
      if(F.dp[kk]<0)continue;
      var cv=frCover(F,kk,P);if(cv<.35)continue;
      var p=fr(uf*2+S[2]),qq=p<.22?Math.sin(p/.22*Math.PI):0;
      if(qq>.03){glow(c,S[0],S[1],(2.2+2.6*qq)*sc,'200,232,255',.7*qq*cv);c.fillStyle='rgba(255,255,255,'+.95*qq*cv+')';c.beginPath();c.arc(S[0],S[1],.8*sc,0,TAU);c.fill()}
    }
    c.restore();
  }

  /* ═════════ КИСЛОТА: разъедает картинку пятнами, края светятся ядовитым, потом отступает ═════════ */
  var KACID=[[0,.2],[.1,.7],[.24,1],[.42,1],[.56,.55],[.68,.06],[.76,0],[.86,.45],[.95,.95]];
  var ACC={};
  function acidData(w,h,d){
    var key=w+'x'+h+'x'+(d||0),A=ACC[key];if(A)return A;
    var s=shp(w,h,d),Z=lsize(w,h,2),lw=Z.lw,lh=Z.lh,sx=w/lw,sy=h/lh,N=lw*lh,cn=new Float32Array(N),fn=new Float32Array(N),mk=0,i,j;
    for(j=0;j<lh;j++)for(i=0;i<lw;i++,mk++){
      var x=(i+.5)*sx,y=(j+.5)*sy,dp=-sdist(s,x,y),wx=x/h*3.2,wy=y/h*3.2;
      var v=fbmS(wx+fbmS(wx*.6,wy*.6,2)*1.6,wy+fbmS(wx*.6+5,wy*.6+2,2)*1.6,5);
      var c0=clamp((v-.3)*2.1,0,1);
      /* с краёв разъедает раньше, чем в середине */
      c0=clamp(c0-(s.circ?.4:.16)*(1-sm(0,s.circ?s.r*.75:h*.3,dp)),0,1);
      cn[mk]=c0;fn[mk]=fbmS(wx*11+3,wy*11+1,2);
    }
    var r=rng(606),bub=[],n;
    for(n=0;n<(s.circ?14:26);n++){
      var bx=s.circ?s.cx+(r()*2-1)*s.r*.85:r()*w,by=s.circ?s.cy+(r()*2-1)*s.r*.85:r()*h;
      bub.push([bx,by,r(),1+Math.floor(r()*2)]);
    }
    A=ACC[key]={cn:cn,fn:fn,bub:bub,s:s,lw:lw,lh:lh,sx:sx,sy:sy};
    return A;
  }
  function fxAcid(c,w,h,u,col,base,d){
    var E=env(u,KACID),uf=fr(u*LOOPS);if(E<.01)return;
    var A=acidData(w,h,d),s=A.s,L=lres(w,h,2,'acid'),dt=L.im.data,th=E*.95-.02,k=0,m=0,i,j,sc=s.circ?s.r:h;
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4,m++){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy;
        if(s.circ&&sdist(s,x,y)>s.r*.06)continue;
        var md=th-A.cn[m],R=0,G=0,B=0,Al=0,fv=A.fn[m];
        if(md>0){
          /* съеденное место: тёмная выемка, у самого края ещё светится */
          var inr=Math.exp(-md/.07);
          R=lerp(7,95,inr*.7)+fv*14;G=lerp(14,215,inr*.75)+fv*24;B=lerp(5,48,inr*.6)+fv*8;Al=.9;
        }else{
          var rr=-md,g1=Math.exp(-rr/.03),b1=Math.exp(-Math.pow((rr-.07)/.04,2));
          var wg=g1*.95,wb=b1*.5*(1-g1);
          var aa=wg+wb*(1-wg);
          if(aa>.003){R=(205*wg+96*wb*(1-wg))/aa;G=(255*wg+78*wb*(1-wg))/aa;B=(88*wg+22*wb*(1-wg))/aa;Al=aa}
        }
        /* ядовитый дым над разъеденным */
        var fm=fbmY(x/sc*2.1,y/sc*1.5,uf,3,4,1),sm2=sm(.46,.86,fm)*.2*Math.min(1,E*1.5);
        if(sm2>.01){var a3=sm2+Al*(1-sm2);R=(150*sm2+R*Al*(1-sm2))/a3;G=(232*sm2+G*Al*(1-sm2))/a3;B=(110*sm2+B*Al*(1-sm2))/a3;Al=a3}
        dt[k]=R;dt[k+1]=G;dt[k+2]=B;dt[k+3]=clamp(Al,0,1)*255;
      }
    }
    c.save();clipShape(c,s,0);put(c,L,w,h);c.restore();
    /* блики на мокрых краях и пузыри в разъеденных местах */
    c.save();clipShape(c,s,0);
    var q=sc/100+.45,n;
    for(n=0;n<A.bub.length;n++){
      var b=A.bub[n],ix=Math.min(A.lw-1,Math.floor(b[0]/A.sx)),iy=Math.min(A.lh-1,Math.floor(b[1]/A.sy)),md2=th-A.cn[iy*A.lw+ix];
      if(md2<.06)continue;
      var p=fr(uf*b[3]+b[2]),al=Math.min(1,(md2-.06)/.1);
      if(p<.78){
        var rad=(.6+3.3*Math.sqrt(p/.78))*q;
        c.fillStyle='rgba(150,235,90,'+.16*al+')';c.beginPath();c.arc(b[0],b[1],rad,0,TAU);c.fill();
        c.strokeStyle='rgba(215,255,150,'+.8*al+')';c.lineWidth=Math.max(.7,q*.6);c.beginPath();c.arc(b[0],b[1],rad,0,TAU);c.stroke();
        c.fillStyle='rgba(255,255,230,'+.85*al+')';c.beginPath();c.arc(b[0]-rad*.35,b[1]-rad*.35,Math.max(.5,rad*.24),0,TAU);c.fill();
      }else{
        var z=(p-.78)/.22;c.strokeStyle='rgba(200,255,140,'+(1-z)*.75*al+')';c.lineWidth=Math.max(.6,q*.5);c.beginPath();c.arc(b[0],b[1],(3.9+z*4)*q,0,TAU);c.stroke();
      }
    }
    c.restore();
    /* свечение у края аватарки */
    if(s.circ){
      c.save();c.globalCompositeOperation='lighter';
      var gg=c.createRadialGradient(s.cx,s.cy,s.r*.9,s.cx,s.cy,s.r*1.2);gg.addColorStop(0,'rgba(120,255,60,0)');gg.addColorStop(.4,'rgba(120,255,60,'+.34*Math.min(1,E*1.4)+')');gg.addColorStop(1,'rgba(120,255,60,0)');
      c.fillStyle=gg;c.beginPath();c.arc(s.cx,s.cy,s.r*1.22,0,TAU);c.fill();c.restore();
    }
  }

  /* ═════════ МОЛНИИ: сперва набегают тучи, бьют тонкие разряды, потом гроза уходит ═════════ */
  var KBOLT=[[0,.3],[.1,1],[.36,1],[.5,.18],[.6,0],[.7,.65],[.8,1],[.92,.6]];
  function bolt(x0,y0,x1,y1,disp,rnd,iters){
    var pts=[[x0,y0],[x1,y1]],it,k;
    for(it=0;it<iters;it++){
      var np=[pts[0]];
      for(k=0;k<pts.length-1;k++){
        var a=pts[k],b=pts[k+1],mx=(a[0]+b[0])/2,my=(a[1]+b[1])/2,dx=b[0]-a[0],dy=b[1]-a[1],len=Math.sqrt(dx*dx+dy*dy)||1;
        var off=(rnd()-.5)*disp;np.push([mx-dy/len*off,my+dx/len*off],b);
      }
      pts=np;disp*=.55;
    }
    return pts;
  }
  var STRK=[1,.9,.12,.04,.85,.6,.2,.4,.32,.2,.12,.07,.03];
  function strokePts(c,pts){c.beginPath();c.moveTo(pts[0][0],pts[0][1]);for(var i=1;i<pts.length;i++)c.lineTo(pts[i][0],pts[i][1]);c.stroke()}
  /* настоящая молния тонкая: яркая жила, вокруг слабое голубое сияние */
  function drawBolt(c,B,I,lw){
    c.save();c.globalCompositeOperation='lighter';c.lineJoin='round';c.lineCap='round';
    var all=[B.main].concat(B.br),i,k,widths=[[9,.05],[4,.13],[1.8,.4]];
    for(k=0;k<widths.length;k++){
      c.strokeStyle='rgba(120,160,255,'+widths[k][1]*I+')';
      for(i=0;i<all.length;i++){c.lineWidth=lw*widths[k][0]*(i?.55:1);strokePts(c,all[i])}
    }
    c.strokeStyle='rgba(245,248,255,'+Math.min(1,I*1.05)+')';
    for(i=0;i<all.length;i++){c.lineWidth=lw*(i?.45:.85);strokePts(c,all[i])}
    c.restore();
  }
  var BT=[.05,.11,.17,.26,.34,.58,.68,.75,.82,.9];
  var BOLTC={};
  function boltSet(w,h,d){
    var key='b'+w+'x'+h+'x'+(d||0);if(BOLTC[key])return BOLTC[key];
    var s=shp(w,h,d),out=[],n,r=rng(d?77:1234);
    for(n=0;n<BT.length;n++){
      var x0=s.circ?s.cx+(r()-.5)*s.r*1.5:w*(.1+.8*r()),x1=x0+(r()-.5)*w*(d?.25:.18),B;
      var y0=s.circ?Math.max(-2,s.cy-s.r*1.3):-3,y1=s.circ?s.cy+s.r*(.2+.9*r()):h+3;
      B={main:bolt(x0,y0,x1,y1,(y1-y0)*.5,r,7),br:[]};
      var m=B.main,b,nb=2+Math.floor(r()*3);
      for(b=0;b<nb;b++){
        var pi=4+Math.floor(r()*(m.length-14)),p=m[pi],dir=(r()<.5?-1:1),len=(y1-y0)*(.22+.3*r());
        B.br.push(bolt(p[0],p[1],p[0]+dir*len*(.5+r()*.7),p[1]+len*(.55+.45*r()),len*.45,r,5));
      }
      out.push({B:B,t0:BT[n],dur:.034,seed:n});
    }
    return BOLTC[key]={list:out,s:s};
  }
  function fxBolt(c,w,h,u,col,base,d){
    var E=env(u,KBOLT),uf=fr(u*LOOPS);if(E<.01)return;
    var S=boltSet(w,h,d),s=S.s,lw=Math.max(1,h/(d?95:75)),i,fl=0,list=[];
    for(i=0;i<S.list.length;i++){
      var e0=S.list[i],t=((u-e0.t0)%1+1)%1/e0.dur;
      if(t<0||t>=1)continue;
      var amp=HOLD?1:sm(.22,.6,env(e0.t0,KBOLT));if(amp<=.01)continue;
      var I=STRK[Math.min(STRK.length-1,Math.floor(t*STRK.length))]*(1-t*.3)*amp;
      if(I>.02){list.push([e0,I]);fl=Math.max(fl,I)}
    }
    /* грозовые тучи: тёмные, внутри вспыхивают, когда бьёт молния */
    var L=lres(w,h,d?3:4,'bolt'),dt=L.im.data,k=0,ii,jj,sc=s.circ?s.r:h,cl=sm(0,.75,E)*.74;
    for(jj=0;jj<L.lh;jj++){
      for(ii=0;ii<L.lw;ii++,k+=4){
        var x=(ii+.5)*L.sx,y=(jj+.5)*L.sy;
        if(s.circ&&sdist(s,x,y)>0)continue;
        var cn=fbmX(x/sc*.9,y/sc*1.5,uf,4,3,1),dn=clamp((cn-.28)*1.8,0,1);
        var top=s.circ?1:clamp(1.15-y/h,.45,1),a=(.28+.72*dn)*cl*top;
        var lit=fl*(.35+.65*dn);
        dt[k]=14+120*lit;dt[k+1]=18+140*lit;dt[k+2]=34+190*lit;dt[k+3]=clamp(a+lit*.18,0,.85)*255;
      }
    }
    c.save();clipShape(c,s,0);put(c,L,w,h);c.restore();
    c.save();
    for(i=0;i<list.length;i++)drawBolt(c,list[i][0].B,list[i][1],lw);
    if(fl>0){
      c.globalCompositeOperation='lighter';
      var fg=c.createLinearGradient(0,0,0,h);fg.addColorStop(0,'rgba(170,195,255,'+.26*fl+')');fg.addColorStop(1,'rgba(120,150,255,'+.08*fl+')');
      c.fillStyle=fg;
      if(s.circ){sqPath(c,s.cx,s.cy,s.r);c.fill()}else c.fillRect(0,0,w,h);
    }
    c.restore();
  }

  function fxRadar(c,w,h,u,col,base,d){
    var s=shp(w,h,d),L=lres(w,h,d?2:3,'radar'),dt=L.im.data,i,j,k=0,cx=s.cx,cy=s.circ?s.cy:h*.54,Rr=s.circ?s.r:h*.92,phi=fr(u*LOOPS)*TAU-Math.PI/2;
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy,th=Math.atan2(y-cy,x-cx),dl=((phi-th)%TAU+TAU)%TAU;
        var tr=dl<3.4?Math.exp(-dl*1.55):0,core=dl<.05?(1-dl/.05):0;
        var rd=Math.sqrt((x-cx)*(x-cx)+(y-cy)*(y-cy))/Rr,fall=1-.3*clamp(rd,0,1.4);
        var a2=clamp(tr*.5*fall+core*.5,0,.95),a1=.4;
        var ao=a2+a1*(1-a2),cr=(110*a2*(tr*.2+core*.8)+ (0*a1*(1-a2)))/ao;
        var rr=(80*a2+4*a1*(1-a2))/ao,gg=(255*a2+22*a1*(1-a2))/ao,bb=(150*a2+10*a1*(1-a2))/ao;
        dt[k]=rr;dt[k+1]=gg;dt[k+2]=bb;dt[k+3]=ao*255;
      }
    }
    c.save();clipShape(c,s,0);put(c,L,w,h);
    var lw=Math.max(1,h/110);
    /* кольца, перекрестие, деления */
    c.strokeStyle='rgba(90,255,160,.32)';c.lineWidth=lw;
    var q;for(q=1;q<=4;q++){c.beginPath();c.arc(cx,cy,Rr*q/4,0,TAU);c.stroke()}
    c.beginPath();c.moveTo(cx-Rr*1.6,cy);c.lineTo(cx+Rr*1.6,cy);c.moveTo(cx,cy-Rr*1.2);c.lineTo(cx,cy+Rr*1.2);c.stroke();
    c.strokeStyle='rgba(90,255,160,.5)';
    for(q=0;q<72;q++){var ta=q/72*TAU,l0=Rr*(q%6===0?.93:.97);c.beginPath();c.moveTo(cx+Math.cos(ta)*l0,cy+Math.sin(ta)*l0);c.lineTo(cx+Math.cos(ta)*Rr,cy+Math.sin(ta)*Rr);c.stroke()}
    /* цели: загораются, когда луч проходит */
    c.globalCompositeOperation='lighter';
    var r=rng(2718),n;
    for(n=0;n<(s.circ?6:9);n++){
      var ba=r()*TAU,br=Rr*(.2+.7*r()),bx=cx+Math.cos(ba)*br,by=cy+Math.sin(ba)*br;
      if(!s.circ){bx=w*(.05+.9*r());by=h*(.12+.76*r())}
      var bd=((phi-Math.atan2(by-cy,bx-cx))%TAU+TAU)%TAU,br2=bd<5?Math.exp(-bd*.85):0;
      if(br2>.03){glow(c,bx,by,6*(h/100+.5),'120,255,170',br2*.55);c.fillStyle='rgba(200,255,225,'+br2+')';var z=1.6*(h/100+.5);c.fillRect(bx-z,by-z,z*2,z*2)}
    }
    c.restore();
    /* строки развёртки и рамка */
    c.save();c.fillStyle='rgba(0,0,0,.14)';for(q=0;q<h;q+=3)c.fillRect(0,q,w,1);c.restore();
    c.save();c.strokeStyle='rgba(90,255,160,.6)';c.shadowColor='rgba(90,255,160,.9)';c.shadowBlur=6;c.lineWidth=lw*1.2;
    if(s.circ){sqPath(c,cx,cy,Rr-1);c.stroke()}else c.strokeRect(1,1,w-2,h-2);
    c.restore();
  }

  /* ═════════ ГЛИТЧ ═════════ */
  function chans(base){
    if(base.__ch)return base.__ch;
    var w=base.width,h=base.height,sc=base.getContext('2d').getImageData(0,0,w,h),o=[],k,i;
    for(k=0;k<3;k++){
      var cv=document.createElement('canvas');cv.width=w;cv.height=h;var cx=cv.getContext('2d'),im=cx.createImageData(w,h),dd=im.data,sd=sc.data;
      for(i=0;i<sd.length;i+=4){dd[i+k]=sd[i+k];dd[i+3]=sd[i+3]}
      cx.putImageData(im,0,0);o.push(cv);
    }
    base.__ch=o;return o;
  }
  var GB=[[.04,.05],[.17,.04],[.31,.07],[.5,.035],[.63,.06],[.83,.045]];
  function fxGlitch(c,w,h,u,col,base,d){
    var s=shp(w,h,d),uf=fr(u*LOOPS);
    if(!base)return;
    var bw=base.width,bh=base.height,ax=bw/w,ay=bh/h,i,b=null,p=0;
    for(i=0;i<GB.length;i++){var t=((uf-GB[i][0])%1+1)%1;if(t<GB[i][1]){b=i;p=t/GB[i][1];break}}
    c.save();
    clipShape(c,s,0);
    var step=Math.floor(u*PER*24);
    if(b===null){
      /* между всплесками картинка почти ровная: редкие подёргивания на пиксель и строки развёртки */
      var jit=hash(step,7,1)<.04?(hash(step,8,1)-.5)*w*.012:0;
      c.globalCompositeOperation='source-over';c.drawImage(base,0,0,bw,bh,jit,0,w,h);
    }else{
      var ch=chans(base),I=Math.sin(Math.PI*p),rn=rng(GB[i][0]*1000+step*7+3);
      var sx=w*.014*I*(.6+rn()*.8);
      c.fillStyle='#000';if(s.circ){sqPath(c,s.cx,s.cy,s.r+1);c.fill()}else c.fillRect(0,0,w,h);
      c.globalCompositeOperation='lighter';
      var roll=rn()<.3?(rn()-.5)*h*.2*I:0;
      var sl=[],n,cnt=4+Math.floor(rn()*5);
      for(n=0;n<cnt;n++)sl.push({y:rn()*h,hh:Math.max(2,rn()*h*.16),dx:(rn()-.5)*w*.22*I});
      function drawCh(ox,k2){
        /* основа */
        c.drawImage(ch[k2],0,0,bw,bh,ox,roll,w,h);
      }
      drawCh(sx,0);drawCh(0,1);drawCh(-sx,2);
      /* сдвинутые полосы: заменяем кусок картинки смещённой копией */
      for(n=0;n<sl.length;n++){
        var S=sl[n],sy=Math.max(0,S.y),hh=Math.min(S.hh,h-sy);if(hh<1)continue;
        c.globalCompositeOperation='source-over';c.fillStyle='#000';c.fillRect(0,sy,w,hh);
        c.globalCompositeOperation='lighter';
        c.drawImage(ch[0],0,sy*ay,bw,hh*ay,S.dx+sx*1.6,sy,w,hh);
        c.drawImage(ch[1],0,sy*ay,bw,hh*ay,S.dx,sy,w,hh);
        c.drawImage(ch[2],0,sy*ay,bw,hh*ay,S.dx-sx*1.6,sy,w,hh);
      }
      /* цветные блоки */
      c.globalCompositeOperation='lighter';
      var nb=1+Math.floor(rn()*3);
      for(n=0;n<nb;n++){
        c.fillStyle=rn()<.5?'rgba(255,0,110,'+.22*I+')':'rgba(0,255,230,'+.18*I+')';
        c.fillRect(rn()*w*.8,rn()*h,w*(.05+rn()*.2),Math.max(2,h*(.03+rn()*.12)));
      }
    }
    /* строки и зерно */
    c.globalCompositeOperation='source-over';
    c.fillStyle='rgba(0,0,0,'+(b===null?.12:.2)+')';var yy;for(yy=0;yy<h;yy+=3)c.fillRect(0,yy,w,1);
    var gn=Math.round((w*h)/(b===null?2600:700)),q2=rng(step*31+5);
    for(i=0;i<gn;i++){c.fillStyle='rgba(255,255,255,'+(.12+q2()*.25)+')';c.fillRect(q2()*w,q2()*h,Math.max(1,w/300),Math.max(1,h/120))}
    c.restore();
  }

  /* ═════════ ПЫЛЬНАЯ БУРЯ: заметает с головой, проясняется, заметает снова и под конец чуть-чуть песка ═════════ */
  var KDUST=[[0,.12],[.1,.75],[.18,1],[.34,1],[.45,.25],[.52,0],[.6,.12],[.7,.85],[.78,1],[.9,.42]];
  function fxDust(c,w,h,u,col,base,d){
    var E=env(u,KDUST),uf=fr(u*LOOPS);
    var s=shp(w,h,d),L=lres(w,h,d?2:3,'dust'),dt=L.im.data,i,j,k=0,sc=s.circ?s.r:h;
    var gust=(.8+.2*Math.sin(TAU*uf+.6)),Ew=Math.pow(E,.85);
    if(E>.02){
      for(j=0;j<L.lh;j++){
        for(i=0;i<L.lw;i++,k+=4){
          var x=(i+.5)*L.sx,y=(j+.5)*L.sy;
          var n0=fbmX(x/sc*.9,y/sc*1.3,uf,3,3,-1),n1=fbmX(x/sc*1.9+4,y/sc*2.1,uf,3,4,-1),n2=fbmX(x/sc*.45+8,y/sc*5.5,uf,2,3,-1);
          var den=clamp(.62*n0+.46*n1+.4*n2-.1,0,1)*gust;
          var dens=clamp(den*Ew*1.4+Ew*Ew*.16-.05,0,1);
          var a=sm(.1,.55,dens)*.94;
          if(s.circ){var sd=sdist(s,x,y);a*=1-sm(0,s.r*.3,sd)}
          var tl=clamp(.35+.65*(1-y/h),0,1),dv=Math.pow(dens,.8);
          dt[k]=lerp(118,232,dv*.7+tl*.3);dt[k+1]=lerp(82,192,dv*.7+tl*.3);dt[k+2]=lerp(46,128,dv*.7+tl*.3);dt[k+3]=a*255;
        }
      }
      c.save();put(c,L,w,h);c.restore();
    }
    /* полосы ветра и песчинки: чем сильнее буря, тем их больше, но немного песка летает и в затишье */
    var r=rng(99),n,sc2=h/100+.4,vis=clamp(E*1.1+.12,0,1);
    c.save();c.globalCompositeOperation='source-over';
    for(n=0;n<(s.circ?16:26);n++){
      var ky=1+(n%3),ph=r(),len=(20+r()*70)*sc2,yy=r()*h,x0=((uf*ky+ph)%1)*(w+len*2)-len,al=.18+.25*r(),gt=r();
      if(gt>vis)continue;
      var lg=c.createLinearGradient(x0-len,0,x0,0);lg.addColorStop(0,'rgba(240,215,165,0)');lg.addColorStop(1,'rgba(245,222,175,'+al+')');
      c.fillStyle=lg;c.fillRect(x0-len,yy,len,Math.max(1,sc2*.9));
    }
    for(n=0;n<(s.circ?40:70);n++){
      var ky2=2+(n%3),ph2=r(),xx=((uf*ky2+ph2)%1)*(w+20)-10,yy2=r()*h+Math.sin(TAU*(uf*ky2+ph2)*2)*h*.02,al2=.35+.4*r(),g2=r();
      if(g2>vis+.05)continue;
      c.fillStyle='rgba(250,230,190,'+al2+')';c.fillRect(xx,yy2,Math.max(1,sc2*.9),Math.max(1,sc2*.9));
    }
    c.restore();
  }

  /* ═════════ РАССТРЕЛ: очереди попаданий, вспышки, трещины в стекле; потом всё затихает и повторяется ═════════ */
  var SHC={};
  function shotSet(w,h,d){
    var key=w+'x'+h+'x'+(d||0);if(SHC[key])return SHC[key];
    var s=shp(w,h,d),r=rng(d?515:2026),list=[],R=(s.circ?s.r*.085:h*.05),B=[[.04,8],[.31,10],[.63,7]],bi,i,n,kk;
    var STEP=.0105;
    for(bi=0;bi<B.length;bi++){
      var st=B[bi][0],cnt=B[bi][1],x0,y0,x1,y1;
      if(s.circ){var a0=r()*TAU,a1=a0+Math.PI*(.7+.7*r());x0=s.cx+Math.cos(a0)*s.r*.8;y0=s.cy+Math.sin(a0)*s.r*.8;x1=s.cx+Math.cos(a1)*s.r*.8;y1=s.cy+Math.sin(a1)*s.r*.8}
      else{x0=w*(.05+.2*r());x1=w*(.72+.23*r());if(r()<.5){var tt=x0;x0=x1;x1=tt}y0=h*(.22+.56*r());y1=h*(.22+.56*r())}
      for(i=0;i<cnt;i++){
        var f=cnt>1?i/(cnt-1):.5,px=lerp(x0,x1,f)+(r()-.5)*R*3.2,py=lerp(y0,y1,f)+(r()-.5)*R*3.2;
        var ro=R*(.9+.5*r()),nr=6+Math.floor(r()*4),rays=[],ang0=r()*TAU;
        for(kk=0;kk<nr;kk++){
          var an=ang0+(kk+.6*r())/nr*TAU,L=ro*(kk%3===0?3.4+r()*4.6:1.3+r()*2.5),pts=[],q;
          for(q=1;q<=4;q++){var da=(r()-.5)*.1;pts.push([Math.cos(an+da*q)*L*q/4,Math.sin(an+da*q)*L*q/4])}
          rays.push({a:an,L:L,pts:pts});
        }
        var cr=[];for(kk=0;kk<9;kk++)cr.push(.78+.45*r());
        list.push({t0:st+i*STEP,life:(cnt-i)*STEP+.17,x:px,y:py,ro:ro,rays:rays,cr:cr,seed:i+bi*20});
      }
    }
    return SHC[key]={list:list,s:s,R:R};
  }
  function fxShot(c,w,h,u,col,base,d){
    var S=shotSet(w,h,d),s=S.s,R=S.R,i,q=Math.max(1,h/110+.3),flash=0,drawn=[];
    c.save();clipShape(c,s,s.circ?s.r*.08:0);
    for(i=0;i<S.list.length;i++){
      var H=S.list[i],a=HOLD?.03+.0001*i:((u-H.t0)%1+1)%1;
      if(!HOLD&&a>H.life)continue;
      var vis=HOLD?1:Math.min(1,a/.003)*(1-sm(H.life*.66,H.life,a)),fl=(!HOLD&&a<.013)?1-a/.013:0;
      drawn.push([H,a,vis,fl]);flash=Math.max(flash,fl);
    }
    /* общая вспышка выстрелов по всему экрану */
    if(flash>0){c.fillStyle='rgba(255,236,200,'+.1*flash+')';if(s.circ){sqPath(c,s.cx,s.cy,s.r);c.fill()}else c.fillRect(0,0,w,h)}
    var n,k;
    for(n=0;n<drawn.length;n++){
      var H2=drawn[n][0],age=drawn[n][1],vs=drawn[n][2],x=H2.x,y=H2.y,ro=H2.ro;
      /* копоть вокруг пробоины */
      var sg=c.createRadialGradient(x,y,ro*.5,x,y,ro*4.2);sg.addColorStop(0,'rgba(0,0,0,'+.45*vs+')');sg.addColorStop(1,'rgba(0,0,0,0)');c.fillStyle=sg;c.fillRect(x-ro*4.2,y-ro*4.2,ro*8.4,ro*8.4);
      /* трещины: тёмная подложка и светлая жила */
      c.lineCap='round';c.lineJoin='round';
      for(k=0;k<H2.rays.length;k++){
        var rY=H2.rays[k],ex=Math.min(1,age/.006+.25);
        c.strokeStyle='rgba(0,0,0,'+.32*vs+')';c.lineWidth=Math.max(1,q*.9);c.beginPath();c.moveTo(x+.7,y+.7);
        for(var z=0;z<rY.pts.length;z++){if(z/rY.pts.length>ex)break;c.lineTo(x+rY.pts[z][0]+.7,y+rY.pts[z][1]+.7)}c.stroke();
        c.strokeStyle='rgba(238,244,250,'+.9*vs+')';c.lineWidth=Math.max(.6,q*.42);c.beginPath();c.moveTo(x,y);
        for(z=0;z<rY.pts.length;z++){if(z/rY.pts.length>ex)break;c.lineTo(x+rY.pts[z][0],y+rY.pts[z][1])}c.stroke();
      }
      /* кольца между лучами */
      c.strokeStyle='rgba(225,235,245,'+.55*vs+')';c.lineWidth=Math.max(.5,q*.38);
      for(var rg=0;rg<2;rg++){
        var fr0=rg?.62:.3;c.beginPath();var first=true;
        for(k=0;k<=H2.rays.length;k++){
          var rr2=H2.rays[k%H2.rays.length],pp=rr2.pts[Math.min(rr2.pts.length-1,Math.floor(fr0*4))],px2=x+pp[0]*H2.cr[k%9],py2=y+pp[1]*H2.cr[k%9];
          if(first){c.moveTo(px2,py2);first=false}else if((k+rg)%3===0)c.moveTo(px2,py2);else c.lineTo(px2,py2);
        }
        c.stroke();
      }
      /* сама пробоина */
      c.fillStyle='rgba(3,3,4,'+.95*vs+')';c.beginPath();
      for(k=0;k<9;k++){var ak=k/9*TAU,rk=ro*H2.cr[k];if(k)c.lineTo(x+Math.cos(ak)*rk,y+Math.sin(ak)*rk);else c.moveTo(x+Math.cos(ak)*rk,y+Math.sin(ak)*rk)}
      c.closePath();c.fill();
      c.strokeStyle='rgba(255,255,255,'+.55*vs+')';c.lineWidth=Math.max(.5,q*.4);c.stroke();
      /* вспышка, искры и осколки в первый миг */
      var fl2=drawn[n][3];
      if(fl2>0||age<.04){
        c.save();c.globalCompositeOperation='lighter';
        if(fl2>0){glow(c,x,y,ro*(4+4*fl2),'255,226,160',.9*fl2);c.fillStyle='rgba(255,252,235,'+fl2+')';c.beginPath();c.arc(x,y,ro*(.8+.8*fl2),0,TAU);c.fill()}
        var rp=rng(H2.seed*17+5);
        for(k=0;k<7;k++){
          var ap=rp()*TAU,vp=(.6+rp()*1.6)*ro*7,tp=Math.min(1,age/.04),dxp=Math.cos(ap)*vp*tp,dyp=Math.sin(ap)*vp*tp+tp*tp*ro*3,alp=(1-tp)*.9;
          if(alp<=0)continue;
          c.fillStyle='rgba(255,210,130,'+alp+')';c.fillRect(x+dxp,y+dyp,Math.max(1,q*.9),Math.max(1,q*.9));
          if(k<3){c.strokeStyle='rgba(255,190,100,'+alp*.6+')';c.lineWidth=Math.max(.6,q*.5);c.beginPath();c.moveTo(x+dxp,y+dyp);c.lineTo(x+dxp*.82,y+dyp*.82);c.stroke()}
        }
        c.restore();
      }
    }
    c.restore();
  }


  var DEFS=[
    {id:'bolt',n:'Молния',f:fxBolt},{id:'fire',n:'Огонь',f:fxFire},{id:'frost',n:'Заморозка',f:fxFrost},{id:'acid',n:'Кислота',f:fxAcid},
    {id:'radar',n:'Радар',f:fxRadar},{id:'glitch',n:'Глитч',f:fxGlitch,base:1},{id:'dust',n:'Пыльная буря',f:fxDust},{id:'shot',n:'Расстрел',f:fxShot}
  ];
  var BANNER=[{id:'',n:'Без эффекта'}].concat(DEFS),AVATAR=[{id:'',n:'Без эффекта'}].concat(DEFS);
  function find(list,id){for(var i=0;i<list.length;i++)if(list[i].id===id)return list[i];return list[0]}
  return {
    PER:PER,FR:FR,BANNER:BANNER,AVATAR:AVATAR,parse:parse,
    /* в окошках выбора показываем эффект на полную силу */
    setHold:function(v){HOLD=!!v},
    hasBanner:function(id){return !!find(BANNER,id).f},
    hasAvatar:function(id){return !!find(AVATAR,id).f},
    needsBase:function(id){return !!find(BANNER,id).base},
    /* баннер: c — холст w×h, u — фаза 0..1 за 8 секунд, base — готовая картинка баннера (нужна только глитчу) */
    banner:function(c,w,h,u,id,col,base){var e=find(BANNER,id);if(e.f)e.f(c,w,h,u,col||[154,107,255],base,0)},
    /* аватарка: холст S×S, круг диаметром d по центру */
    avatar:function(c,S,d,u,id,col,base){var e=find(AVATAR,id);if(e.f)e.f(c,S,S,u,col||[154,107,255],base,d)}
  };
})();

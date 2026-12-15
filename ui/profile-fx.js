/* Эффекты профиля ЛУПИК: баннер и аватарка. Восемь штук: четыре стихии и четыре «обычных».
   Всё считается кодом, картинок нет. Каждый эффект зациклен: фаза u идёт от 0 до 1 за 2 секунды,
   поэтому анимацию можно записать в 30 кадров и показывать по кругу (так она попадает на Touch Bar).
   Огонь, дым и пыль считаются по пикселям на уменьшенной картинке с шумом, который сам повторяется за круг. */
var PFX=(function(){
  var TAU=Math.PI*2,PER=2;
  function rng(seed){var a=seed>>>0;return function(){a=(a+0x6D2B79F5)>>>0;var t=a;t=Math.imul(t^(t>>>15),t|1);t^=t+Math.imul(t^(t>>>7),t|61);return((t^(t>>>14))>>>0)/4294967296}}
  function clamp(v,a,b){return v<a?a:(v>b?b:v)}
  function sm(a,b,x){var t=(x-a)/(b-a);t=t<0?0:(t>1?1:t);return t*t*(3-2*t)}
  function lerp(a,b,t){return a+(b-a)*t}
  function parse(h){h=String(h||'').replace('#','');if(h.length===3)h=h.charAt(0)+h.charAt(0)+h.charAt(1)+h.charAt(1)+h.charAt(2)+h.charAt(2);var n=parseInt(h,16);if(isNaN(n)||h.length!==6)return [154,107,255];return [(n>>16)&255,(n>>8)&255,n&255]}
  function hash(a,b,c){var h=Math.imul(a|0,374761393)+Math.imul(b|0,668265263)+Math.imul(c|0,2147483647);h=Math.imul(h^(h>>>13),1274126177);return((h^(h>>>16))>>>0)/4294967296}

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
  /* шум, который за круг уезжает вверх (или вниз) ровно на целый период: мелкие детали едут быстрее крупных */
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

  /* ───── уменьшенная картинка: считаем по пикселям на ней, потом растягиваем ───── */
  var LR={};
  function lres(w,h,k){
    var lw=Math.max(8,Math.round(w/k)),lh=Math.max(8,Math.round(h/k)),key=lw+'x'+lh,L=LR[key];
    if(!L){var cv=document.createElement('canvas');cv.width=lw;cv.height=lh;var cx=cv.getContext('2d');L=LR[key]={cv:cv,cx:cx,im:cx.createImageData(lw,lh),lw:lw,lh:lh}}
    L.sx=w/lw;L.sy=h/lh;return L;
  }
  function put(c,L,w,h,mode){
    L.cx.putImageData(L.im,0,0);c.save();c.imageSmoothingEnabled=true;try{c.imageSmoothingQuality='high'}catch(e){}
    if(mode)c.globalCompositeOperation=mode;c.drawImage(L.cv,0,0,w,h);c.restore();
  }
  /* форма: прямоугольник (баннер) или круг (аватарка) */
  function shp(w,h,d){return d?{circ:1,cx:w/2,cy:h/2,r:d/2,w:w,h:h}:{circ:0,w:w,h:h,r:h/2,cx:w/2,cy:h/2}}
  function sdist(s,x,y){return s.circ?Math.sqrt((x-s.cx)*(x-s.cx)+(y-s.cy)*(y-s.cy))-s.r:-Math.min(x,s.w-x,y,s.h-y)}
  function clipShape(c,s,grow){if(s.circ){c.beginPath();c.arc(s.cx,s.cy,s.r+(grow||0),0,TAU);c.clip()}}
  function glow(c,x,y,r,rgb,a){
    var g=c.createRadialGradient(x,y,0,x,y,r);g.addColorStop(0,'rgba('+rgb+','+a+')');g.addColorStop(.4,'rgba('+rgb+','+a*.4+')');g.addColorStop(1,'rgba('+rgb+',0)');
    c.fillStyle=g;c.fillRect(x-r,y-r,r*2,r*2);
  }

  /* ═════════ ОГОНЬ ═════════ */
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
    var s=shp(w,h,d),L=lres(w,h,d?2:3),dt=L.im.data,pal=firePal(),i,j,k=0,sc=h;
    var flick=.92+.08*Math.sin(TAU*u*3+1);
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy,heat;
        if(!s.circ){
          var g=(h-y)/h,side=Math.exp(-Math.min(x,w-x)/h*4.5)*.5;
          var n=fbmY(x/h*2.6,y/h*1.8,u,4,4,1);
          /* языки пониже и повыше от места к месту */
          var gh=(fbmS(x/h*.8+3,.5,2)-.5)*.5;
          var reach=clamp(1-g*(1.5-gh)+side*.4,0,1),t=clamp((n-.3)*2.3,0,1);
          heat=t*reach*1.2+reach*reach*.24-(1-reach)*.12;
        }else{
          var sd=sdist(s,x,y),o=sd/s.r,up=clamp((s.cy-y)/(s.r*1.5)+.62,.2,1);
          var n2=fbmY((x-s.cx)/s.r*1.7+3,y/s.r*1.5,u,4,4,1);
          if(sd>=0)heat=(n2*1.35+.12)*(1-sm(0,.5*up,o))*1.1-.1;
          else heat=(n2*1.1+.2)*(1-sm(0,.26,-o))*.85-.05;
        }
        heat=clamp(heat*flick,0,.97);
        var pi=(heat*255)|0;
        dt[k]=pal[pi*4];dt[k+1]=pal[pi*4+1];dt[k+2]=pal[pi*4+2];dt[k+3]=pal[pi*4+3];
      }
    }
    c.save();clipShape(c,s,s.circ?s.r*.9:0);
    put(c,L,w,h);
    /* тёплое свечение у основания */
    c.globalCompositeOperation='lighter';
    if(!s.circ){var gg=c.createLinearGradient(0,h,0,h*.35);gg.addColorStop(0,'rgba(255,110,20,'+.3*flick+')');gg.addColorStop(1,'rgba(255,60,0,0)');c.fillStyle=gg;c.fillRect(0,0,w,h)}
    else{glow(c,s.cx,s.cy+s.r*.2,s.r*1.5,'255,90,10',.16*flick)}
    c.restore();
    /* искры, уходящие вверх */
    var r=rng(41),n;
    c.save();c.globalCompositeOperation='lighter';
    for(n=0;n<(s.circ?14:22);n++){
      var kx=1+(n%2),ph=r(),p=(u*kx+ph)%1,ex,ey,sway=Math.sin(TAU*(u*kx+ph)*2+n)*h*.03;
      if(!s.circ){ex=r()*w+sway;ey=h*1.02-p*h*1.12;r()}
      else{var ang=r()*TAU;ex=s.cx+Math.cos(ang)*s.r*(.9+.2*r())+sway;ey=s.cy+Math.sin(ang)*s.r*.9-p*s.r*1.25}
      var al=(1-p)*(.6+.4*Math.sin(TAU*u*5+n)),rad=(.9+r()*1.2)*(h/90+.4);
      glow(c,ex,ey,rad*3.4,'255,150,40',al*.55);
      c.fillStyle='rgba(255,236,170,'+al+')';c.beginPath();c.arc(ex,ey,rad*.7,0,TAU);c.fill();
    }
    c.restore();
  }

  /* ═════════ МОЛНИИ ═════════ */
  function bolt(x0,y0,x1,y1,disp,rnd,iters){
    var pts=[[x0,y0],[x1,y1]],it,k;
    for(it=0;it<iters;it++){
      var np=[pts[0]];
      for(k=0;k<pts.length-1;k++){
        var a=pts[k],b=pts[k+1],mx=(a[0]+b[0])/2,my=(a[1]+b[1])/2,dx=b[0]-a[0],dy=b[1]-a[1],len=Math.sqrt(dx*dx+dy*dy)||1;
        var off=(rnd()-.5)*disp;np.push([mx-dy/len*off,my+dx/len*off],b);
      }
      pts=np;disp*=.56;
    }
    return pts;
  }
  var STRK=[1,1,.18,.05,.95,.7,.22,.5,.4,.28,.18,.1,.04];
  function strokePts(c,pts){c.beginPath();c.moveTo(pts[0][0],pts[0][1]);for(var i=1;i<pts.length;i++)c.lineTo(pts[i][0],pts[i][1]);c.stroke()}
  function drawBolt(c,B,I,lw){
    c.save();c.globalCompositeOperation='lighter';c.lineJoin='round';c.lineCap='round';
    var all=[B.main].concat(B.br),i;
    c.shadowColor='rgba(110,140,255,'+I+')';c.shadowBlur=lw*7;
    c.strokeStyle='rgba(70,100,255,'+.28*I+')';c.lineWidth=lw*4.2;
    for(i=0;i<all.length;i++){c.lineWidth=(i?lw*2.4:lw*4.2);strokePts(c,all[i])}
    c.shadowBlur=lw*2;c.strokeStyle='rgba(150,180,255,'+.8*I+')';
    for(i=0;i<all.length;i++){c.lineWidth=(i?lw*.9:lw*1.7);strokePts(c,all[i])}
    c.shadowBlur=0;c.strokeStyle='rgba(245,248,255,'+I+')';
    for(i=0;i<all.length;i++){c.lineWidth=(i?lw*.38:lw*.75);strokePts(c,all[i])}
    c.restore();
  }
  var BOLTC={};
  function boltSet(w,h,d){
    var key='b'+w+'x'+h+'x'+(d||0);if(BOLTC[key])return BOLTC[key];
    var s=shp(w,h,d),out=[],n,r=rng(d?77:1234);
    for(n=0;n<2;n++){
      var x0=w*(.18+.64*r()),x1=x0+(r()-.5)*w*(d?.3:.22),B;
      B={main:bolt(x0,-4,x1,h+4,h*.42,r,6),br:[]};
      var m=B.main,b;
      for(b=0;b<3;b++){
        var pi=2+Math.floor(r()*(m.length-8)),p=m[pi],dir=(r()<.5?-1:1),len=h*(.28+.3*r());
        B.br.push(bolt(p[0],p[1],p[0]+dir*len*(.5+r()*.6),p[1]+len*(.6+.4*r()),len*.5,r,4));
      }
      out.push({B:B,t0:n===0?.06:.56,dur:.2});
    }
    return BOLTC[key]={list:out,s:s};
  }
  function fxBolt(c,w,h,u,col,base,d){
    var S=boltSet(w,h,d),s=S.s,lw=Math.max(1.3,h/(d?66:52)),i,fl=0;
    c.save();
    /* постоянная «корона»: короткие разряды по краю, меняются 12 раз за круг */
    var step=Math.floor(u*12),rr=rng(step*131+9),n,cn=d?4:5;
    c.globalCompositeOperation='lighter';c.lineJoin='round';
    for(n=0;n<cn;n++){
      var px,py,ang;
      if(s.circ){ang=rr()*TAU;px=s.cx+Math.cos(ang)*s.r;py=s.cy+Math.sin(ang)*s.r}
      else{var e=rr()*2*(w+h),side=e<w?0:(e<w+h?1:(e<2*w+h?2:3));
        if(side===0){px=e;py=0;ang=Math.PI/2}else if(side===1){px=w;py=e-w;ang=Math.PI}else if(side===2){px=e-w-h;py=h;ang=-Math.PI/2}else{px=0;py=e-2*w-h;ang=0}}
      var pts=[[px,py]],len=(8+rr()*20)*(h/100+.5),q;
      for(q=1;q<=5;q++){var aa=ang+(rr()-.5)*1.3;px+=Math.cos(aa)*len/5;py+=Math.sin(aa)*len/5;pts.push([px,py])}
      c.shadowColor='rgba(120,150,255,.9)';c.shadowBlur=lw*3;c.strokeStyle='rgba(190,210,255,'+(.45+.4*rr())+')';c.lineWidth=lw*.7;strokePts(c,pts);
    }
    c.shadowBlur=0;
    /* вспышки */
    for(i=0;i<S.list.length;i++){
      var e0=S.list[i],t=((u-e0.t0)%1+1)%1/e0.dur;
      if(t>=0&&t<1){
        var I=STRK[Math.min(STRK.length-1,Math.floor(t*STRK.length))]*(1-t*.35);
        if(I>.02){drawBolt(c,e0.B,I,lw);fl=Math.max(fl,I)}
      }
    }
    if(fl>0){
      c.globalCompositeOperation='lighter';c.fillStyle='rgba(120,150,255,'+.16*fl+')';
      if(s.circ){c.beginPath();c.arc(s.cx,s.cy,s.r,0,TAU);c.fill()}else c.fillRect(0,0,w,h);
    }
    c.restore();
  }

  /* ═════════ ЗАМОРОЗКА ═════════ */
  var FRC={};
  function frostData(w,h,d){
    var key=w+'x'+h+'x'+(d||0),F=FRC[key];if(F)return F;
    var s=shp(w,h,d),L=lres(w,h,2),N=L.lw*L.lh,th=new Float32Array(N),rd=new Float32Array(N),dp=new Float32Array(N),mk=0,i,j;
    var T0=(d?s.r*.17:h*.2);
    for(j=0;j<L.lh;j++)for(i=0;i<L.lw;i++,mk++){
      var x=(i+.5)*L.sx,y=(j+.5)*L.sy,sd=sdist(s,x,y);dp[mk]=-sd;
      var wx=x/h*3.2,wy=y/h*3.2,q=fbmS(wx+fbmS(wx*.5,wy*.5,2)*1.4,wy+fbmS(wx*.5+9,wy*.5,2)*1.4,4);
      var rg=Math.pow(1-Math.abs(2*fbmS(wx*2.3+4,wy*2.3,4)-1),2.4);
      th[mk]=T0*(.35+1.15*q);rd[mk]=rg;
    }
    var r=rng(515),sp=[],n;
    for(n=0;n<40;n++){var k2=Math.floor(r()*N);sp.push([k2,r()])}
    F=FRC[key]={th:th,rd:rd,dp:dp,sp:sp,T0:T0,s:s};
    return F;
  }
  function spike(c,x,y,ang,len,wd){
    var ca=Math.cos(ang),sa=Math.sin(ang),px=-sa,py=ca;
    var g=c.createLinearGradient(x,y,x+ca*len,y+sa*len);g.addColorStop(0,'rgba(210,240,255,.85)');g.addColorStop(1,'rgba(150,210,250,.9)');
    c.fillStyle=g;c.beginPath();c.moveTo(x+px*wd,y+py*wd);c.lineTo(x+ca*len,y+sa*len);c.lineTo(x-px*wd,y-py*wd);c.closePath();c.fill();
    c.strokeStyle='rgba(255,255,255,.75)';c.lineWidth=.8;c.beginPath();c.moveTo(x+px*wd,y+py*wd);c.lineTo(x+ca*len,y+sa*len);c.stroke();
  }
  function fxFrost(c,w,h,u,col,base,d){
    var F=frostData(w,h,d),s=F.s,L=lres(w,h,2),dt=L.im.data,pulse=1+.1*Math.sin(TAU*u),k=0,i,j,T0=F.T0;
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k++){
        var o=k*4,x=(i+.5)*L.sx,y=(j+.5)*L.sy,depth=F.dp[k],cover,rg=F.rd[k];
        if(depth<0){dt[o]=dt[o+1]=dt[o+2]=dt[o+3]=0;continue}
        cover=clamp((F.th[k]*pulse-depth)/(T0*.32),0,1);
        var ar=cover*(.26+.55*rg),rr2=Math.pow(rg,.9);
        var cr=lerp(130,240,rr2),cg=lerp(190,250,rr2),cb=lerp(238,255,rr2);
        /* холодная дымка у края и по всей картинке */
        var vg=.07+.22*(1-sm(0,T0*2.2,depth)),mist=0;
        var mn=fbmX(x/h*1.6,y/h*1.2,u,3,4,1);mist=sm(.45,.8,mn)*.26*(s.circ?1:sm(.2,.9,y/h));
        var a2=ar+vg*(1-ar)+mist*(1-ar-vg*(1-ar)*0);
        var tr=(cr*ar+120*vg*(1-ar)+215*mist*(1-ar))/Math.max(.001,ar+vg*(1-ar)+mist*(1-ar));
        var tg=(cg*ar+190*vg*(1-ar)+235*mist*(1-ar))/Math.max(.001,ar+vg*(1-ar)+mist*(1-ar));
        var tb=(cb*ar+255*vg*(1-ar)+255*mist*(1-ar))/Math.max(.001,ar+vg*(1-ar)+mist*(1-ar));
        dt[o]=tr;dt[o+1]=tg;dt[o+2]=tb;dt[o+3]=clamp(a2,0,1)*255;
      }
    }
    c.save();clipShape(c,s,0);put(c,L,w,h);c.restore();
    /* ледяные кристаллы по краю */
    var r=rng(88),n,cnt=s.circ?22:26;
    c.save();
    for(n=0;n<cnt;n++){
      var len=(s.circ?s.r*.16:h*.2)*(.4+r()*1.1)*(1+.06*Math.sin(TAU*u+n)),wd=(s.circ?s.r*.035:h*.03)*(.7+r()*.7),px,py,ang;
      if(s.circ){ang=r()*TAU;px=s.cx+Math.cos(ang)*(s.r-1);py=s.cy+Math.sin(ang)*(s.r-1);spike(c,px,py,ang+Math.PI,len,wd)}
      else{
        var side=r();
        if(side<.55){px=r()*w;py=0;spike(c,px,py,Math.PI/2+(r()-.5)*.4,len,wd)}
        else if(side<.8){px=r()*w;py=h;spike(c,px,py,-Math.PI/2+(r()-.5)*.4,len*.8,wd)}
        else if(side<.9){px=0;py=r()*h;spike(c,px,py,(r()-.5)*.5,len*.9,wd)}
        else{px=w;py=r()*h;spike(c,px,py,Math.PI+(r()-.5)*.5,len*.9,wd)}
      }
    }
    c.restore();
    /* блики на льду */
    c.save();c.globalCompositeOperation='lighter';
    var gr=rng(303),gn;
    for(gn=0;gn<5;gn++){
      var gx,gy,gph=gr();
      if(s.circ){var ga=gr()*TAU,gd=s.r*(.55+.4*gr());gx=s.cx+Math.cos(ga)*gd;gy=s.cy+Math.sin(ga)*gd}
      else{gx=gr()*w;gy=gr()*h}
      var p=((u+gph)%1),q=p<.3?Math.sin(p/.3*Math.PI):0;
      if(q>.02){var rad=(3+4*q)*(h/100+.5);glow(c,gx,gy,rad*2.4,'200,235,255',.55*q);
        c.strokeStyle='rgba(255,255,255,'+.9*q+')';c.lineWidth=1;c.beginPath();c.moveTo(gx-rad*1.5,gy);c.lineTo(gx+rad*1.5,gy);c.moveTo(gx,gy-rad*1.5);c.lineTo(gx,gy+rad*1.5);c.stroke()}
    }
    c.restore();
  }

  /* ═════════ КИСЛОТА ═════════ */
  function aLevel(s,x,u){
    var h=s.h,w=s.w;
    if(!s.circ)return h*.73+.026*h*Math.sin(TAU*(x/w*2+u))+.016*h*Math.sin(TAU*(x/w*5-u*2));
    return s.cy+s.r*.3+.03*s.r*Math.sin(TAU*(x/w*2+u))+.018*s.r*Math.sin(TAU*(x/w*5-u*2));
  }
  function fxAcid(c,w,h,u,col,base,d){
    var s=shp(w,h,d),L=lres(w,h,2),dt=L.im.data,i,j,k=0,sc=s.circ?s.r:h;
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy,sd=sdist(s,x,y),yl=aLevel(s,x,u),R=0,G=0,B=0,A=0;
        if((s.circ?sd<0:true)&&y>yl){
          var dep=clamp((y-yl)/(s.circ?(s.cy+s.r-yl):(h-yl)),0,1);
          var cn=fbmY(x/sc*3.4,y/sc*3.4,u,3,4,-1),cs=Math.pow(1-Math.abs(2*cn-1),5)*(1-dep*.55);
          R=lerp(120,25,Math.pow(dep,.7))+cs*140;G=lerp(255,125,Math.pow(dep,.7))+cs*110;B=lerp(70,22,Math.pow(dep,.7))+cs*70;
          A=.66+.2*cs;
          var rim=1-sm(0,3.2*(sc/100+.4),y-yl);R=lerp(R,225,rim*.8);G=lerp(G,255,rim*.8);B=lerp(B,160,rim*.8);A=Math.max(A,rim*.95);
        }else if(sd<(s.circ?s.r*.5:0)||!s.circ){
          /* ядовитый дым над поверхностью */
          var fm=fbmY(x/sc*2.2,y/sc*1.6,u,3,4,1),up=clamp((yl-y)/(sc*.9),0,1);
          var a=sm(.42,.82,fm)*.4*(1-up*up)*(s.circ?(1-sm(0,s.r*.5,sd)):1);
          R=140;G=235;B=85;A=a;
        }
        dt[k]=R;dt[k+1]=G;dt[k+2]=B;dt[k+3]=clamp(A,0,1)*255;
      }
    }
    c.save();put(c,L,w,h);c.restore();
    /* свечение у края аватарки */
    if(s.circ){
      c.save();c.globalCompositeOperation='lighter';
      var gg=c.createRadialGradient(s.cx,s.cy,s.r*.86,s.cx,s.cy,s.r*1.18);gg.addColorStop(0,'rgba(120,255,60,.0)');gg.addColorStop(.35,'rgba(120,255,60,.38)');gg.addColorStop(1,'rgba(120,255,60,0)');
      c.fillStyle=gg;c.beginPath();c.arc(s.cx,s.cy,s.r*1.2,0,TAU);c.fill();c.restore();
    }else{
      c.save();c.globalCompositeOperation='lighter';var g2=c.createLinearGradient(0,h,0,h*.45);g2.addColorStop(0,'rgba(90,255,60,.22)');g2.addColorStop(1,'rgba(90,255,60,0)');c.fillStyle=g2;c.fillRect(0,0,w,h);c.restore();
    }
    c.save();clipShape(c,s,s.circ?s.r*.2:0);
    var r=rng(606),n,sc2=sc/100+.45;
    /* пузыри */
    for(n=0;n<(s.circ?9:14);n++){
      var bx=s.circ?s.cx+(r()*2-1)*s.r*.7:r()*w,ph=r(),rad=(1.3+r()*2.8)*sc2,p=(u+ph)%1,ylx=aLevel(s,bx,u),bot=s.circ?s.cy+s.r*.92:h-2;
      if(s.circ&&Math.abs(bx-s.cx)>s.r*.85)continue;
      var by=lerp(bot,ylx,p*p*.4+p*.6);
      if(p<.94){
        c.fillStyle='rgba(210,255,170,.14)';c.beginPath();c.arc(bx,by,rad,0,TAU);c.fill();
        c.strokeStyle='rgba(220,255,190,.75)';c.lineWidth=Math.max(.8,sc2*.7);c.beginPath();c.arc(bx,by,rad,0,TAU);c.stroke();
        c.fillStyle='rgba(255,255,255,.85)';c.beginPath();c.arc(bx-rad*.35,by-rad*.35,rad*.28,0,TAU);c.fill();
      }else{
        var q=(p-.94)/.06;c.strokeStyle='rgba(220,255,170,'+(1-q)*.8+')';c.lineWidth=1;c.beginPath();c.ellipse(bx,ylx,rad*(1+q*2.2),rad*(.35+q*.5),0,0,TAU);c.stroke();
      }
    }
    /* капли сверху */
    for(n=0;n<(s.circ?4:5);n++){
      var dx=s.circ?s.cx+(r()*1.2-.6)*s.r*.8:w*(.08+.84*(n+.3*r())/5),ph2=r(),p2=(u+ph2)%1,top=s.circ?s.cy-Math.sqrt(Math.max(0,s.r*s.r-(dx-s.cx)*(dx-s.cx))):0;
      var Lmax=(s.circ?s.r*.7:h*.42)*(.6+.5*r()),wd=(1.5+r()*1.4)*sc2,lev=aLevel(s,dx,u);
      var dripCol='rgba(120,255,60,.92)';
      if(p2<.6){
        var q2=Math.pow(p2/.6,1.4),len=Lmax*q2;
        var gdr=c.createLinearGradient(dx-wd,0,dx+wd,0);gdr.addColorStop(0,'rgba(60,170,30,.95)');gdr.addColorStop(.4,'rgba(170,255,100,.98)');gdr.addColorStop(1,'rgba(60,170,30,.95)');
        c.fillStyle=gdr;c.beginPath();c.moveTo(dx-wd*.8,top);c.lineTo(dx+wd*.8,top);c.lineTo(dx+wd*.55,top+len);c.arc(dx,top+len,wd*.55+.6*q2*sc2,0,Math.PI);c.closePath();c.fill();
        c.fillStyle='rgba(255,255,230,.85)';c.beginPath();c.arc(dx-wd*.2,top+len-wd*.3,wd*.22,0,TAU);c.fill();
      }else{
        var q3=(p2-.6)/.4,fy=top+Lmax+q3*q3*(lev-top-Lmax+h*.05);
        if(fy<lev){c.fillStyle=dripCol;c.beginPath();c.ellipse(dx,fy,wd*.55,wd*.85,0,0,TAU);c.fill();c.fillStyle='rgba(255,255,230,.8)';c.beginPath();c.arc(dx-wd*.15,fy-wd*.25,wd*.2,0,TAU);c.fill()}
        else{var sp=clamp((fy-lev)/(h*.12),0,1);c.strokeStyle='rgba(200,255,150,'+(1-sp)*.8+')';c.lineWidth=1;c.beginPath();c.ellipse(dx,lev,wd*(1+sp*3),wd*(.3+sp*.6),0,0,TAU);c.stroke()}
      }
    }
    c.restore();
  }

  /* ═════════ РАДАР ═════════ */
  function fxRadar(c,w,h,u,col,base,d){
    var s=shp(w,h,d),L=lres(w,h,d?2:3),dt=L.im.data,i,j,k=0,cx=s.cx,cy=s.circ?s.cy:h*.54,Rr=s.circ?s.r:h*.92,phi=u*TAU-Math.PI/2;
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
    if(s.circ){c.beginPath();c.arc(cx,cy,Rr-1,0,TAU);c.stroke()}else c.strokeRect(1,1,w-2,h-2);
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
    var s=shp(w,h,d);
    if(!base)return;
    var bw=base.width,bh=base.height,ax=bw/w,ay=bh/h,i,b=null,p=0;
    for(i=0;i<GB.length;i++){var t=((u-GB[i][0])%1+1)%1;if(t<GB[i][1]){b=i;p=t/GB[i][1];break}}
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
      c.fillStyle='#000';if(s.circ){c.beginPath();c.arc(s.cx,s.cy,s.r+1,0,TAU);c.fill()}else c.fillRect(0,0,w,h);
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

  /* ═════════ ПЫЛЬНАЯ БУРЯ ═════════ */
  function fxDust(c,w,h,u,col,base,d){
    var s=shp(w,h,d),L=lres(w,h,d?2:3),dt=L.im.data,i,j,k=0,sc=s.circ?s.r:h;
    var gust=.78+.22*Math.sin(TAU*u+.6);
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy;
        var n0=fbmX(x/sc*.9,y/sc*1.3,u,3,3,-1),n1=fbmX(x/sc*1.9+4,y/sc*2.1,u,3,4,-1),n2=fbmX(x/sc*.45+8,y/sc*5.5,u,2,3,-1);
        var den=clamp(.62*n0+.46*n1+.4*n2-.1,0,1)*gust;
        var a=sm(.12,.58,den)*.92;
        var ve=s.circ?0:.26*(1-sm(0,.22,Math.min(x,w-x)/w));
        a=clamp(a+ve*(1-a),0,.92);
        if(s.circ){var sd=sdist(s,x,y);a*=1-sm(0,s.r*.3,sd)}
        var tl=clamp(.35+.65*(1-y/h),0,1),dv=Math.pow(den,.8);
        dt[k]=lerp(118,230,dv*.7+tl*.3);dt[k+1]=lerp(82,190,dv*.7+tl*.3);dt[k+2]=lerp(46,125,dv*.7+tl*.3);dt[k+3]=a*255;
      }
    }
    c.save();put(c,L,w,h);
    /* полосы ветра и песчинки */
    var r=rng(99),n,sc2=h/100+.4;
    c.globalCompositeOperation='source-over';
    for(n=0;n<(s.circ?16:26);n++){
      var ky=1+(n%3),ph=r(),len=(20+r()*70)*sc2,yy=r()*h,x0=((u*ky+ph)%1)*(w+len*2)-len,al=.18+.25*r();
      var lg=c.createLinearGradient(x0-len,0,x0,0);lg.addColorStop(0,'rgba(240,215,165,0)');lg.addColorStop(1,'rgba(245,222,175,'+al+')');
      c.fillStyle=lg;c.fillRect(x0-len,yy,len,Math.max(1,sc2*.9));
    }
    for(n=0;n<(s.circ?40:70);n++){
      var ky2=2+(n%3),ph2=r(),xx=((u*ky2+ph2)%1)*(w+20)-10,yy2=r()*h+Math.sin(TAU*(u*ky2+ph2)*2)*h*.02;
      c.fillStyle='rgba(250,230,190,'+(.35+.4*r())+')';c.fillRect(xx,yy2,Math.max(1,sc2*.9),Math.max(1,sc2*.9));
    }
    c.restore();
  }

  /* ═════════ МИГАЮЩАЯ ЛАМПА ═════════ */
  var LAMP=[1,1,1,.12,1,.05,.05,1,1,1,.45,1,1,1,1,.04,1,.3,.04,1,1,1,1,1,1,.1,1,1,.08,.85,.08,1,1,1,1,1,1,1,1,1];
  function lampL(u){
    var n=LAMP.length,sp=u*n,i=Math.floor(sp)%n,f=sp-Math.floor(sp),a=LAMP[i],b=LAMP[(i+1)%n];
    return lerp(a,b,sm(.72,1,f))*(.96+.04*Math.sin(TAU*u*37));
  }
  function fxLamp(c,w,h,u,col,base,d){
    var s=shp(w,h,d),L=lres(w,h,d?2:3),dt=L.im.data,i,j,k=0,sc=s.circ?s.r:h,lt=lampL(u);
    var lx=s.circ?s.cx:w*.5,ly=s.circ?Math.max(8,s.cy-s.r-10):h*.13,step=Math.floor(u*PER*12);
    for(j=0;j<L.lh;j++){
      for(i=0;i<L.lw;i++,k+=4){
        var x=(i+.5)*L.sx,y=(j+.5)*L.sy,dx=x-lx,dy=y-ly,dist=Math.sqrt(dx*dx+dy*dy)+.001;
        var ang=Math.atan2(Math.abs(dx),dy),cone=dy>0?1-sm(.55,1.05,ang):.15;
        var fall=1/(1+Math.pow(dist/(sc*(s.circ?1.05:.62)),2.0));
        var light=lt*(cone*fall*1.35+.1*fall);
        var gr=(hash(i,j,step)-.5)*.08;
        var aD=clamp(.9-light*1.05+gr,.04,.94);
        var aW=clamp(light*.34,0,.45);
        var ao=aW+aD*(1-aW);
        dt[k]=(255*aW+3*aD*(1-aW))/ao;dt[k+1]=(226*aW+6*aD*(1-aW))/ao;dt[k+2]=(150*aW+4*aD*(1-aW))/ao;dt[k+3]=ao*255;
      }
    }
    c.save();clipShape(c,s,0);put(c,L,w,h);c.restore();
    /* сама лампа на шнуре */
    c.save();
    var q=Math.max(1,h/100+.35);
    c.strokeStyle='rgba(20,20,18,.95)';c.lineWidth=Math.max(1,q*.9);c.beginPath();c.moveTo(lx,-4);c.lineTo(lx,ly-5*q);c.stroke();
    c.fillStyle='rgba(30,31,29,.97)';c.beginPath();c.moveTo(lx-2.6*q,ly-2.4*q);c.lineTo(lx-1.1*q,ly-6*q);c.lineTo(lx+1.1*q,ly-6*q);c.lineTo(lx+2.6*q,ly-2.4*q);c.closePath();c.fill();
    c.globalCompositeOperation='lighter';
    if(lt>.02)glow(c,lx,ly,28*q,'255,232,160',.7*lt);
    glow(c,lx,ly,6*q,'255,170,70',.12+.0);
    c.globalCompositeOperation='source-over';
    var bg=c.createRadialGradient(lx,ly,0,lx,ly,3.1*q);bg.addColorStop(0,'rgba(255,252,225,'+(.18+.82*lt)+')');bg.addColorStop(1,'rgba(255,205,110,'+(.08+.85*lt)+')');
    c.fillStyle=bg;c.beginPath();c.arc(lx,ly,3.1*q,0,TAU);c.fill();
    c.restore();
  }

  var DEFS=[
    {id:'bolt',n:'Молния',f:fxBolt},{id:'fire',n:'Огонь',f:fxFire},{id:'frost',n:'Заморозка',f:fxFrost},{id:'acid',n:'Кислота',f:fxAcid},
    {id:'radar',n:'Радар',f:fxRadar},{id:'glitch',n:'Глитч',f:fxGlitch,base:1},{id:'dust',n:'Пыльная буря',f:fxDust},{id:'lamp',n:'Мигающая лампа',f:fxLamp}
  ];
  var BANNER=[{id:'',n:'Без эффекта'}].concat(DEFS),AVATAR=[{id:'',n:'Без эффекта'}].concat(DEFS);
  function find(list,id){for(var i=0;i<list.length;i++)if(list[i].id===id)return list[i];return list[0]}
  return {
    PER:PER,BANNER:BANNER,AVATAR:AVATAR,parse:parse,
    hasBanner:function(id){return !!find(BANNER,id).f},
    hasAvatar:function(id){return !!find(AVATAR,id).f},
    needsBase:function(id){return !!find(BANNER,id).base},
    /* баннер: c — холст w×h, u — фаза 0..1, base — готовая картинка баннера (нужна только глитчу) */
    banner:function(c,w,h,u,id,col,base){var e=find(BANNER,id);if(e.f)e.f(c,w,h,u,col||[154,107,255],base,0)},
    /* аватарка: холст S×S, круг диаметром d по центру */
    avatar:function(c,S,d,u,id,col,base){var e=find(AVATAR,id);if(e.f)e.f(c,S,S,u,col||[154,107,255],base,d)}
  };
})();

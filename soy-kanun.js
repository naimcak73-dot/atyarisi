/* soy-kanun.js — Gunluk-Arastirma arsivinden tasma kucuk hafiza (19.12.2026).
   Yalnız GERI TEST + YARIM-YARIMA görmüş hücreler; "gözlem" etiketli olanlar
   bilgi amaçlıdır, puana karışmaz. Kaynak: Gunluk-Arastirma ARAP-SOY MASASI
   (374 gun / ~35.700 Arap starti) + Orjin Kanunu v2 (36.915 start).
   Ayrica: sayfa gecis animasyonu + kardes sayfa on-yuklemesi (hiz hissi). */
(function(){
  // ---- tasma stili (tek yerde) ----
  var css='.soyRozet{display:inline-block;font-size:10px;font-weight:700;border-radius:8px;padding:0 6px;margin-left:4px;vertical-align:middle;cursor:help}'
        +'.soyRozet.arti{background:#1d4a2c;color:#9ff0b6;border:1px solid #2e7d46}'
        +'.soyRozet.eksi{background:#4a3a1d;color:#f0d69f;border:1px solid #7d642e}'
        +'@keyframes soyGiris{from{opacity:0;transform:translateY(7px)}to{opacity:1;transform:none}}'
        +'html{animation:soyGiris .22s ease-out}'
        +'.btn,a,button{transition:background .12s ease,border-color .12s ease,transform .12s ease}';
  try{document.head.insertAdjacentHTML('beforeend','<style>'+css+'</style>');}catch(e){}

  // Turkce normalize (buyuk kucuk + nokta/dot uyumsuzluklari icin)
  function norm(s){
    s=String(s||'').toUpperCase();
    var m={'İ':'I','Ş':'S','Ğ':'G','Ü':'U','Ö':'O','Ç':'C','Â':'A'};
    s=s.replace(/[İŞĞÜÖÇÂ]/g,function(c){return m[c]||c;});
    return s.replace(/\(.*?\)/g,' ').replace(/[^A-Z0-9 ]/g,' ').replace(/\s+/g,' ').trim();
  }

  // pist: null=hepsi, [min,max]: mesafe bandi (kapali aralik)
  var K=[
    // --- Arap soy kanunu (baba adi x pist x mesafe) ---
    {baba:'DAYIBEY',        pist:'KUM',     bant:[0,1400],  kar:2.79, not:'KANUN+ 1400- alti kum'},
    {baba:'SABURAY',        pist:'KUM',     bant:[0,1400],  kar:2.18, not:'KANUN+ 1400- alti kum'},
    {baba:'BALIKHAN',       pist:'KUM',     bant:[0,1400],  kar:2.10, not:'KANUN+ 1400- alti kum'},
    {baba:'SULTAN DE FAUST',pist:'KUM',     bant:null,      kar:3.01, not:'gözlem: kumda favoriteler üstü'},
    {baba:'AFRIKAANDER',    pist:'SENTETIK',bant:null,      kar:2.47, not:'KANUN sentetik genel'},
    {baba:'YILMABASAR',     pist:'KUM',     bant:[1800,2200],kar:2.59,not:'KANUN 2000 kum'},
    {baba:'BILGIN',         pist:'CIM',     bant:[0,1400],  kar:2.33, not:'gözlem: ISLAK kisa çimde güçlü'},
    {baba:'BILGIN',         pist:'CIM',     bant:[2101,9e4],kar:0.00, not:'KANUN- uzun çimde sifir'},
    {baba:'TAMERINOGLU',    pist:'SENTETIK',bant:[1401,1800],kar:0.00,not:'KANUN- n55 orta sentetik'},
    {baba:'TIGRES LIGHT',   pist:'KUM',     bant:[0,1400],  kar:0.16, not:'KANUN- kisa kum'},
    {baba:'CAS',            pist:'KUM',     bant:[1401,2100],kar:0.00,not:'gözlem-: islek kumda sifir'},
    // --- Orjin kanunu v2 (baba ulkesi, Ingilizler) ---
    {ulke:'USA', pist:'KUM', bant:[0,1400], kar:1.15, not:'ORJIN+ ABD kiltesi kisa kum'},
    {ulke:'JPN', pist:null,  bant:null, yas:2, kar:1.35, not:'ORJIN+ Japon aygiri 2 yas'},
    {ulke:'IRE', pist:'KUM', bant:null,  kar:0.72, not:'ORJIN- Irlandali kumda zayif'}
  ];

  var CANUN_HUCRE=null;
  try{ fetch('veri/soy-kanun.json',{cache:'no-cache'}).then(function(r){return r.ok?r.json():null;})
    .then(function(j){ if(j&&j.hucre&&j.hucre.length){CANUN_HUCRE=j.hucre;} }).catch(function(){}); }catch(e){}

  function bul(h,race){
    var bn=norm(h.Baba), pis=norm(race.Pist);
    var ms=Number(race.Mesafe)||0, yas=Number(h.YasRakam)||0;
    var ulke=(String(h.Baba).match(/\((USA|IRE|JPN|GB|FR|GER)\)/i)||[])[1];
    // 1) guncel fabrika hafizasi (veri/soy-kanun.json — her sabah KOPRU ile tazelenir)
    var HK=CANUN_HUCRE||[];
    var best=null,bestSk=-1;
    for(var j=0;j<HK.length;j++){
      var c=HK[j];
      if(norm(c.b)!==bn) continue;
      if(c.z&&c.z.length===1&&c.z!==String(pis).charAt(0)) continue;
      if(c.seh&&c.seh!==norm(race.Sehir||'')) continue;
      if(c.mes){ if(Number(c.mes)!==ms) continue; }
      else if(c.mb&&c.mb!=='SEH'){ var lo=c.mb==='KISA'?0:c.mb==='ORTA'?1400:1800, hi=c.mb==='KISA'?1300:c.mb==='ORTA'?1700:99999;
        if(!(ms>=lo&&ms<=hi)) continue; }
      if(c.yb){ var yb=String(c.yb);
        if(yb==='UY') continue;
        if(yb.indexOf('+')>=0){ if(yas<parseInt(yb,10)) continue; }
        else if(yas!==parseInt(yb,10)) continue; }
      if(c.yt&&String(c.yt)!==String(yas)) continue;
      var sk=(c.mes?4:0)+(c.mb&&c.mb!=='SEH'?2:0)+(c.z&&c.z.length===1?1:0)+(c.seh?1:0);
      var kar=Math.max(c.lift,0.01);
      if(sk>bestSk||(sk===bestSk&&best&&kar<Math.max(best.lift,0.01))){best=c;bestSk=sk;}
    }
    if(best&&bestSk>=2) return {kar:Math.max(best.lift,0.01),
      not:(best.t?'TERS · ':'')+(best.yb||best.yt||'')+' '+(best.mb||'')+(best.mes?' '+best.mes+'m':'')+' '+(best.z||'')+' '+(best.seh||'')+' · n='+best.n};
    // 2) eski gomulu liste (ulke/orjin hucreleri + ag agina yedek)
    var sonuc=null;
    for(var i=0;i<K.length;i++){
      var k=K[i];
      if(k.baba && norm(k.baba)!==bn) continue;
      if(k.ulke && String(ulke||'').toUpperCase()!==k.ulke) continue;
      if(k.pist && k.pist!==pis) continue;
      if(k.bant && !(ms>=k.bant[0]&&ms<=k.bant[1])) continue;
      if(k.yas && yas!==k.yas) continue;
      if(!sonuc||k.kar<sonuc.kar) sonuc=k; // kotu hücreler öncelikli görünsün
    }
    return sonuc;
  }

  window.soyRozet=function(h,race){
    try{
      var k=bul(h,race); if(!k) return '';
      var arti=k.kar>=1.15;
      var cls=arti?'arti':'eksi';
      var ik=arti?'\u271A':'\u25BD';
      var kat=k.kar===0?'0\u00D7':(Math.round(k.kar*100)/100+'\u00D7');
      var mes=race.Mesafe?('/'+race.Mesafe+'m'):'', pist=(race.Pist||'');
      return '<span class="soyRozet '+cls+'" title="Gunluk-Arastirma kanun hucresi: '+esc(k.not)+' ('+pist+mes+') — kazanma katsayısı. 200 günlük test: etki NET koşullarda güçlü; favori payı %25 altındaysa nişan zayıftır — çıpa değil, ancak sürpriz adayı.">'+ik+' '+kat+'</span>';
    }catch(e){return '';}
  };
  function esc(s){return String(s==null?'':s).replace(/&/g,'&amp;').replace(/</g,'&lt;');}

  // kardes sayfalarini PC bos dururken onden yukle -> gecis ani gorunsun
  try{
    var onluk=['jokeyler.html','turler.html','performans.html','jokey-matris.html'];
    var go=window.requestIdleCallback||function(f){setTimeout(f,2500)};
    go(function(){onluk.forEach(function(s){try{fetch(s,{method:'GET',cache:'force-cache'}).catch(function(){});}catch(e){}});});
  }catch(e){}
})();

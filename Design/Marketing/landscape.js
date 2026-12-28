// Draw successive ridges with a repeatable silhouette and atmospheric haze.
function landscape(canvas){
 const w=2200,h=1400
 canvas.width=w
 canvas.height=h
 const c=canvas.getContext('2d')
 let seed=425
 const random=()=> (seed=seed*16807%2147483647)/2147483647
 function wash(y,end,a,b){
   const g=c.createLinearGradient(0,y,0,end)
   g.addColorStop(0,a)
   g.addColorStop(1,b)
   return g
 }
 c.fillStyle=wash(0,810,'#cbe7fc','#fff9e6')
 c.fillRect(0,0,w,h)
 for(let i=0;i<100;i++){
   const x=random()*w,y=245+random()*640
   c.fillStyle='rgba(255,255,255,.12)'
   c.beginPath()
   c.ellipse(x,y,random()*300,random()*17,-.045,0,7)
   c.fill()
 }
 function ridge(points,start,end,trees){
   const line=[]
   function split(x,y,u,v,amp){
     if(u-x<2){line[x]=y;return}
     const mid=Math.floor((x+u)/2),z=(y+v)/2+(random()-.5)*amp
     split(x,y,mid,z,amp*.61)
     split(mid,z,u,v,amp*.61)
   }
   for(let i=0;i<points.length-1;i++)split(i*200,points[i],i*200+200,points[i+1],90)
   c.fillStyle=wash(Math.min(...points)-trees*.4,Math.max(...points)+60,start,end)
   c.beginPath()
   c.moveTo(0,h)
   line.forEach((y,x)=>c.lineTo(x,y))
   c.lineTo(w,h)
   c.fill()
   if(!trees)return
   for(let x=0;x<w;x+=1+random()*trees/12){
     let y=line[Math.floor(x)]+6,t=trees*(.08+random()**3)+10
     c.beginPath()
     c.moveTo(x,y-t)
     for(let side of [1,-1]){
       for(let j=0;j<=32;j++){
         const k=side===1?j:32-j
         c.lineTo(x+side*(.045+.12*random())*t*(k/32)**.75,y-t+k*t/31+random()*t*.04)
       }
     }
     c.fill()
   }
 }
 ridge([630,540,660,730,740,850,810,770,705,600,510,570],'#b1cde0','#fff8e4',0)
 ridge([620,718,666,810,805,915,950,900,740,725,670,570],'#83aec8','#e3eee7',0)
 ridge([745,766,890,840,980,990,1030,936,920,776,752,741],'#5a91ad','#c4e1df',16)
 ridge([860,946,945,1050,1070,1170,1120,1020,1000,930,900,810],'#326c86','#9fc9ce',48)
 ridge([1000,1070,1120,1180,1250,1285,1290,1210,1150,1080,1050,999],'#194961','#53869b',125)
 ridge([1190,1250,1330,1380,1400,1410,1410,1400,1390,1310,1220,1150],'#0b2d43','#16405a',245)
 for(const [x,y,s] of [[350,413,1],[420,370,.72],[464,408,.54],[314,368,.44],[1820,466,.55],[1864,441,.8]]){
   c.save()
   c.translate(x,y)
   c.scale(s,s)
   c.fillStyle='#254465'
   c.fill(new Path2D('M-24 -6 Q-8 -6 0 0 Q8 -12 24 -13 Q7 -7 1 6 Q-8 -2 -24 -6'))
   c.restore()
 }
 const data=c.getImageData(0,0,w,h)
 for(let i=0;i<data.data.length;i+=4){
   const d=(random()-.5)*14
   for(let j=0;j<3;j++)data.data[i+j]+=d
 }
 c.putImageData(data,0,0)
}

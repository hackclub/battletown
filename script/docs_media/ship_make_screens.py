"""Draws fake game screenshots for the fake projects (HTML canvas, 800x600) and saves them as PNG.
usage: ship_make_screens.py <out-dir>   (headless Chromium through Playwright; nothing is downloaded)
Files: <slug>-1.png and <slug>-2.png for space-farm, moon-garden, pixel-dungeon, weather-bot, falling-blocks, chat-widget."""
import sys, os
from playwright.sync_api import sync_playwright

PRE = """<canvas id=c width=800 height=600></canvas><script>
const c=document.getElementById('c'),x=c.getContext('2d');
let s=__SEED__;const r=()=>{s=(s*16807)%2147483647;return s/2147483647};
const title=(t,sub)=>{x.fillStyle='rgba(10,12,30,.78)';x.fillRect(250,14,300,58);x.fillStyle='#fff';x.textAlign='center';x.font='bold 22px monospace';x.fillText(t,400,40);x.font='15px monospace';x.fillStyle='#ffd166';x.fillText(sub,400,62);x.textAlign='left'};
const rect=(col,a,b,w,h)=>{x.fillStyle=col;x.fillRect(a,b,w,h)};
const circ=(col,a,b,rad)=>{x.fillStyle=col;x.beginPath();x.arc(a,b,rad,0,7);x.fill()};
const sky=(a,b)=>{const g=x.createLinearGradient(0,0,0,600);g.addColorStop(0,a);g.addColorStop(1,b);x.fillStyle=g;x.fillRect(0,0,800,600)};
"""

SCENES = {
"space-farm": """
sky('#0b1030','#3a2a6b');for(let i=0;i<100;i++){x.fillStyle='rgba(255,255,255,'+(0.3+r()*0.7)+')';x.fillRect(r()*800,r()*250,2,2)}
circ('#e8c07a',660,150,50);circ('#d4a45c',646,136,12);
rect('#4a7c3a',0,320,800,280);for(let i=0;i<12;i++)rect('#3d6830',i*70,320,36,280);
for(let row=0;row<3;row++)for(let col=0;col<5;col++){const px=60+col*140,py=360+row*72;rect('#6b4a2b',px,py,110,56);rect('#57391f',px,py+48,110,8);
 const st=Math.floor(r()*4);for(let k=0;k<3;k++){const cx=px+22+k*32;if(st>0)rect('#5fd16a',cx,py+34-st*7,5,st*7);if(st>2)circ(['#ff6b6b','#ffd166','#c77dff'][(row+k)%3],cx+2,py+16,8)}}
x.fillStyle='#cfd8e8';x.beginPath();x.arc(110,320,64,Math.PI,0);x.fill();x.fillStyle='#8ab4ff';x.beginPath();x.arc(110,320,50,Math.PI,0);x.fill();rect('#2b2f45',99,292,22,28);
rect('#ffd8b0',600,290,18,18);rect('#ef476f',596,308,26,30);rect('#333',598,338,8,16);rect('#333',612,338,8,16);
title('SPACE FARM','Day __A__   Coins __B__');""",
"moon-garden": """
sky('#10163a','#2b3f7a');for(let i=0;i<80;i++){x.fillStyle='rgba(255,255,255,'+(0.3+r()*0.7)+')';x.fillRect(r()*800,r()*300,2,2)}
circ('#f4f1d8',560,170,80);circ('rgba(120,130,170,.35)',540,150,16);circ('rgba(120,130,170,.35)',590,190,10);
x.fillStyle='#1e3b2f';x.beginPath();x.moveTo(0,600);x.lineTo(0,400);x.quadraticCurveTo(200,330,420,420);x.quadraticCurveTo(620,480,800,380);x.lineTo(800,600);x.fill();
for(let i=0;i<9;i++){const px=50+i*85,py=430+(i%3)*30,hgt=40+r()*70;rect('#3fa66a',px,py-hgt,6,hgt);const col=['#ff8fab','#ffd166','#b79cff','#7ae7c7'][i%4];for(let a=0;a<6;a++){circ(col,px+3+Math.cos(a)*14,py-hgt+Math.sin(a)*14,9)}circ('#fff3b0',px+3,py-hgt,7)}
title('MOON GARDEN','Plants watered: __A__');""",
"pixel-dungeon": """
rect('#14121f',0,0,800,600);const T=40;
for(let i=0;i<20;i++)for(let j=0;j<15;j++){const wall=(i==0||j==0||i==19||j==14||(i==6&&j>3&&j<12)||(i==13&&j>1&&j<9)||(j==7&&i>13&&i<18));rect(wall?'#4b4570':((i+j)%2?'#2a2540':'#26223a'),i*T,j*T,T-1,T-1);}
const slime=(i,j)=>{circ('#5fd16a',i*T+20,j*T+24,14);rect('#14121f',i*T+13,j*T+18,5,5);rect('#14121f',i*T+24,j*T+18,5,5)};
slime(3,5);slime(9,9);slime(16,4);slime(10,3);
rect('#ffd166',16*T+14,10*T+8,12,6);rect('#ffd166',16*T+20,10*T+8,4,22);
rect('#ef476f',3*T+10,9*T+8,20,22);rect('#ffd8b0',3*T+12,9*T-2,16,12);
for(let k=0;k<3;k++){x.fillStyle='#ef476f';x.fillRect(20+k*28,560,22,22)}
title('PIXEL DUNGEON','Level __A__   Keys __B__');""",
"weather-bot": """
sky('#7ec8ff','#e6f4ff');circ('#ffd166',640,140,56);
x.fillStyle='#fff';[[150,140,50],[200,130,60],[260,150,45],[420,200,45],[470,190,55]].forEach(a=>{x.beginPath();x.arc(a[0],a[1],a[2],0,7);x.fill()});
rect('#ffffff',130,250,540,300);rect('#dde7f3',130,545,540,5);
x.fillStyle='#16213e';x.font='bold 28px monospace';x.fillText('Portland',160,300);x.font='bold 64px monospace';x.fillText('__A__\\u00b0C',160,380);
x.font='20px monospace';x.fillText('Light rain this afternoon',160,420);
rect('#fff1c9',160,450,480,56);x.fillStyle='#16213e';x.font='bold 22px monospace';x.fillText('Take an umbrella!',190,486);
rect('#eef3fa',470,276,170,40);x.fillStyle='#6b7a90';x.font='16px monospace';x.fillText('Change city',486,302);
title('WEATHER BOT','__B__ cities checked');""",
"falling-blocks": """
rect('#0e1330',0,0,800,600);rect('#1a2150',250,90,300,480);const B=30;
const cols=['#ff6b6b','#ffd166','#5fd16a','#4cc9f0','#c77dff','#ff9f1c','#06d6a0'];
for(let j=8;j<16;j++)for(let i=0;i<10;i++){if(r()<(j>10?0.8:0.35))rect(cols[Math.floor(r()*7)],250+i*B,90+j*B,B-2,B-2)}
[[4,2],[4,3],[5,3],[5,4]].forEach(a=>rect('#4cc9f0',250+a[0]*B,90+a[1]*B,B-2,B-2));
rect('rgba(10,12,30,.8)',580,120,170,120);x.fillStyle='#fff';x.font='16px monospace';x.fillText('Score',596,150);x.font='bold 28px monospace';x.fillText('__A__',596,186);x.font='16px monospace';x.fillText('Rows __B__',596,220);
title('FALLING BLOCKS','Combo x__B__');""",
"chat-widget": """
rect('#e9eef7',0,0,800,600);rect('#ffffff',200,60,400,480);rect('#4a6cf7',200,60,400,56);x.fillStyle='#fff';x.font='bold 20px monospace';x.fillText('Chat',220,95);
const bub=(t,mine,y)=>{const w=Math.min(300,t.length*9.4+30);const xx=mine?580-w:220;rect(mine?'#4a6cf7':'#eef1f6',xx,y,w,38);x.fillStyle=mine?'#fff':'#16213e';x.font='16px monospace';x.fillText(t,xx+14,y+25)};
bub('hi, is this working?',true,140);bub('yes! try sending more',false,196);bub('nice, it scrolls too',true,252);bub('and it keeps the history',false,308);bub('cool',true,364);
rect('#eef1f6',220,470,290,40);x.fillStyle='#8a94a6';x.font='16px monospace';x.fillText('Write a message...',232,496);rect('#4a6cf7',520,470,60,40);x.fillStyle='#fff';x.fillText('Send',530,496);
title('CHAT WIDGET','__A__ messages');"""
}
VARS = {"space-farm": [(7, "12", "340"), (31, "14", "515")], "moon-garden": [(5, "23", ""), (19, "41", "")], "pixel-dungeon": [(3, "2", "1"), (11, "3", "2")],
        "weather-bot": [(2, "12", "5"), (8, "18", "9")], "falling-blocks": [(4, "4820", "6"), (9, "7310", "9")], "chat-widget": [(6, "5", ""), (12, "12", "")]}


def main(out):
    os.makedirs(out, exist_ok=True)
    with sync_playwright() as p:
        b = p.chromium.launch(headless=True, args=["--mute-audio"])
        for slug, body in SCENES.items():
            for n, (seed, a, bb) in enumerate(VARS[slug], 1):
                pg = b.new_page(viewport={"width": 800, "height": 600})
                code = (PRE + body + "</script>").replace("__SEED__", str(seed)).replace("__A__", a).replace("__B__", bb)
                pg.set_content("<body style='margin:0'>" + code)
                pg.locator("#c").screenshot(path=os.path.join(out, f"{slug}-{n}.png"))
                pg.close()
        b.close()


main(sys.argv[1])

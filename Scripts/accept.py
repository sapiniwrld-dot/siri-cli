import pty,os,time,select,sys,tempfile,re,json,shutil,subprocess
# The idea-to-app conversation in the real terminal app, in a throwaway home and project.
# Usage: python3 Scripts/accept.py .build/release/siri && node Scripts/accept-browser.mjs
repo=os.path.dirname(os.path.dirname(os.path.abspath(__file__))); siri=os.path.abspath(sys.argv[1])
S=tempfile.gettempdir()+'/siri-accept'; os.makedirs(S,exist_ok=True)
home=os.path.realpath(tempfile.mkdtemp()); os.mkdir(home+'/.siri-cli')
json.dump({"look":"mono","choseLook":True},open(home+'/.siri-cli/settings.json','w'))
proj=home+'/siri-cli'; subprocess.run(['git','clone','-q',repo,proj],check=True); subprocess.run(['git','remote','remove','origin'],cwd=proj)
log=home+'/opened'; br=home+'/browser'; open(br,'w').write(f'#!/bin/sh\necho "$1" >> {log}\n'); os.chmod(br,0o755)
clean=lambda b: re.sub(r'\x1b(\[[0-9;?]*[A-Za-z]|\][^\x07\x1b]*(\x07|\x1b\\)|[78=>])','',b.decode(errors='replace'))
opened=lambda: open(log).read().split('\n')[:-1] if os.path.exists(log) else []
class Chat:
    def __init__(s):
        s.pid,s.fd=pty.fork()
        if s.pid==0:
            os.chdir(proj); os.environ.update(HOME=home,CFFIXED_USER_HOME=home,TERM='xterm-256color',COLUMNS='130',LINES='50',SIRI_BROWSER=br); os.execv(siri,[siri])
        s.out=b''; s.pump(2.5)
    def pump(s,t):
        end=time.time()+t
        while time.time()<end:
            if select.select([s.fd],[],[],.1)[0]:
                try: s.out+=os.read(s.fd,65536)
                except OSError: return
    def say(s,m,answer=b'y',limit=170):
        at=len(s.out); start=time.time(); os.write(s.fd,m.encode()); s.pump(.3); os.write(s.fd,b'\r'); quiet=0; seen=at; asked=0
        while time.time()-start<limit and quiet<4:
            n=len(s.out); s.pump(1)
            if 'y / N' in clean(s.out[seen:]): seen=len(s.out); asked+=1; os.write(s.fd,answer); s.pump(.5); seen=len(s.out); quiet=0
            elif len(s.out)==n: quiet+=1
            else: quiet=0
        text=clean(s.out[at:]); keep=[]
        for l in re.split(r'[\r\n]+',text):
            l=l.strip()
            if l and not re.match(r'^[╭╰│⠀-⣿◉❯]',l) and not any(l in k for k in keep[-25:]):
                keep=[k for k in keep if k not in l]; keep.append(l)
        print(f'\n>>> {m}   [{time.time()-start-4:.0f}s, asked {asked}x]'); print('\n'.join('    '+k[:190] for k in keep[-14:])); return text
    def quit(s):
        os.write(s.fd,b'/exit\r'); s.pump(1)
        try: os.close(s.fd); os.waitpid(s.pid,0)
        except OSError: pass
bad=[]
def check(ok,t): print('   ',('ok  ' if ok else 'FAIL'),t); (ok or bad.append(t))
pages=lambda: [l for l in subprocess.run(['git','status','--short','-uall'],cwd=proj,capture_output=True,text=True).stdout.split('\n') if l]
c=Chat()
c.say("alright cna we develop a serverless job tracker dashboard",b'n'); check(pages()==[] and opened()==[],'a refusal saves and opens nothing')
c.say("alright cna we develop a serverless job tracker dashboard"); p=pages(); check(len(p)==1 and p[0].endswith('/index.html'),f'one page saved: {p}'); check(len(opened())==1,'opened by itself')
page=proj+'/'+p[0][3:] if p else ''
if page:
    shutil.copy(page,S+'/accept-1.html')
    c.say("i would say just soemthing quick and easy to access"); c.say("make it apple coded"); c.say("add search")
    plan=lambda: json.loads(re.search(r'id="siri-plan">(.*?)</script>',open(page).read()).group(1))
    f=plan()['plan']['tracker']['_0']['fields'][0]['name']
    c.say(f"rename {f} to Employer and add a salary field"); names=[x['name'] for x in plan()['plan']['tracker']['_0']['fields']]; check(names[0]=='Employer' and any('alary' in n for n in names),f'renamed and added: {names}, {plan()["renames"]}')
    shutil.copy(page,S+'/accept-2.html')
    n=len(opened()); c.say("let's go ahead and run it now"); check(len(opened())==n+1,'"run it now" opens it')
    c.quit(); c=Chat(); n=len(opened()); c.say("open my job tracker"); check(len(opened())==n+1 and os.path.samefile(opened()[-1],page),'found after a restart'); c.say("/apps")
    before=open(page).read(); c.say("what does the file LICENSE say?"); check(open(page).read()==before,'an ordinary question leaves the app alone')
    check(pages()==p,f'no other file touched: {pages()}')
c.quit(); shutil.rmtree(home); print('\nRESULT:', 'all passed' if not bad else 'failed: '+'; '.join(bad))
sys.exit(1 if bad else 0)

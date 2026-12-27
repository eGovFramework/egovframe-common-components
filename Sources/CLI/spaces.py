"""MARU's Herdr client. Prompt text never belongs in the app's arguments."""
import json
import os
from pathlib import Path
import shutil
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import herdr_spaces as spaces
import relay
import workbench as w


def command(args):
    if args == ['serve']:
        import mobile_server
        mobile_server.serve(lambda url: print(url,flush=True))
        return
    if args[:1] == ['mobile']:
        import mobile_resume
        return mobile_resume.command(args[1:])
    if args[:1] == ['list'] and len(args) <= 2:
        return spaces.inventory(*args[1:])
    if args == ['sync']:
        return spaces.sync()
    if len(args)==2 and args[0]=='create':
        return spaces.create(args[1])
    if len(args)==4 and args[0] in ('focus','focus-agent','link','unlink'):
        return spaces.select(*args)
    if (len(args)==3 and args[0]=='open') or (len(args)==6 and args[0]=='start' and args[2]=='omp'):
        project,terminal = args[1],args[-1]
        binary = shutil.which('herdr')
        w.require(binary and terminal in ('ghostty','terminal'),'Herdr와 기본 터미널을 확인하세요.')
        if args[0]=='open':
            result = spaces.open_shell(project)
        else:
            w.require(args[4] in ('on','off'),'다음 요청 추천 설정을 확인하세요.')
            app = relay.TERMINALS[terminal]
            w.require(app.is_file() and os.access(app,os.X_OK),'선택한 터미널의 설치 상태를 확인하세요.')
            result = spaces.start(project,'omp',args[3],args[4]=='on',focus_agent=True)
        row = next((p for p in result['projects'] if p['id']==project),None)
        w.require(row and row['space'],'프로젝트 공간을 다시 확인하세요.')
        w.launch_terminal('herdr',terminal,Path(row['path']),binary,spaces=True)
        return result
    if len(args)==3 and args[0]=='start':
        return spaces.start(*args[1:])
    if len(args)==5 and args[0]=='start':
        w.require(args[4] in ('on','off'),'다음 요청 추천 설정을 확인하세요.')
        return spaces.start(args[1],args[2],args[3],args[4]=='on')
    if len(args)==3 and args[0]=='prompt':
        return spaces.prompt(args[1],args[2],sys.stdin.read(4001))
    if len(args)==2 and args[0]=='files':
        import mobile_server
        return mobile_server.files(args[1],sys.stdin.read(201))
    if len(args)==3 and args[0]=='memory':
        return spaces.space_memory.status(spaces.personal_path(args[1]),args[2])
    if len(args)==3 and args[0]=='suggest':
        data = json.loads(sys.stdin.buffer.read(32768))
        w.require(isinstance(data,dict) and all(isinstance(data.get(k),str) for k in ('previous','reply','draft')),'추천 요청을 확인하세요.')
        return spaces.space_memory.predict(spaces.personal_path(args[1]),args[2],data['previous'],data['reply'],data['draft'])
    raise ValueError('maru spaces list [project-id] | sync | create <project> | focus|focus-agent|link|unlink <project> <space> <ticket> | open <project> <terminal> | start <project> <kind> | start <project> omp <permission> on|off <terminal> | prompt <project> <agent> | files <project> | suggest <project> <agent> | memory <project> status|enable|disable | serve | mobile list|allow <device> status|chat|revoke <device>|open <request>|checked <request>')


if __name__=='__main__':
    try:
        result = command(sys.argv[1:])
        if result is not None:
            print(json.dumps(result,ensure_ascii=False))
    except (OSError,RuntimeError,ValueError) as error:
        sys.exit(str(error))

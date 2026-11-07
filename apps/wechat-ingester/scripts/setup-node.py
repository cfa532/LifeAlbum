# Runs only over the user's authenticated SSH connection. Never logs private configuration.
import json, os, pathlib, platform, subprocess, sys, tempfile, time, urllib.request
os.umask(0o077)
def event(kind, **values):
    print(json.dumps(dict(type=kind, **values)), flush=True)
def setup():
    if platform.system()!='Linux': raise RuntimeError('Guided node setup currently supports Linux. Import an existing Mac connection, or ask the node administrator to prepare the receiver.')
    request=json.load(sys.stdin)
    invitation=request['invitation']
    if invitation.get('type')!='lifedrive-user-identity' or not invitation.get('node_id') or not invitation.get('user_id'):
        raise RuntimeError('Choose a device invitation exported from My devices on your phone.')
    roots=set(); identities=[]
    for proc in pathlib.Path('/proc').iterdir():
        if not proc.name.isdigit(): continue
        try:
            if (proc/'comm').read_text().strip()=='Leither': roots.add((proc/'cwd').resolve(strict=True))
            args=(proc/'cmdline').read_bytes().decode().split('\0')
            if args and pathlib.Path(args[0]).name.startswith('lifedrive-identity-') and '-config' in args:
                identities.append((pathlib.Path(args[0]).resolve(strict=True),pathlib.Path(args[args.index('-config')+1])))
        except (OSError,ValueError,UnicodeError): pass
    if len(roots)!=1 or len(set(identities))!=1:
        raise RuntimeError('Could not identify one running LePan installation. Ask the node administrator to check it.')
    root=next(iter(roots));binary,config_file=identities[0]
    config=json.loads(config_file.read_text())
    if pathlib.Path(config['leither_root']).resolve()!=root or config['node_id']!=invitation['node_id']:
        raise RuntimeError('This computer connection does not match the node in the phone invitation.')
    state=pathlib.Path(config['state_dir']).resolve(strict=True)
    target=state/'wechat-receiver.json'
    architecture={'x86_64':'amd64','aarch64':'arm64'}.get(platform.machine())
    if architecture is None: raise RuntimeError('This node architecture is not supported by guided setup yet.')
    receiver=binary.parent/('lifedrive-wechat-receiver-linux-'+architecture)
    if not receiver.is_file() or not os.access(receiver,os.X_OK):
        raise RuntimeError('Update this LePan node to a version that includes WeChat backup, then try again.')
    if target.exists():
        saved=json.loads(target.read_text());device=json.loads(pathlib.Path(saved['device']).read_text())
        if device.get('node_id')!=invitation['node_id'] or device.get('user_id')!=invitation['user_id']:
            raise RuntimeError('This node already receives backups for another LePan account. Its setup was left unchanged.')
    else:
        # A standalone installation must be imported, never silently replaced or stopped.
        import socket
        with socket.socket() as probe:
            try: probe.bind(('127.0.0.1',8787))
            except OSError: raise RuntimeError('An existing WeChat receiver is running. Import the existing Mac connection instead.')
        with tempfile.TemporaryDirectory(prefix='.wechat-setup-',dir=state) as work:
            file=pathlib.Path(work)/'invitation.json';file.write_text(json.dumps(invitation));file.chmod(0o600)
            child=subprocess.Popen([str(receiver),'-configure','-config',str(target),'-node',invitation['node_id'],'-invitation',str(file)],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
            try:
                for line in child.stdout:
                    marker='Verification code:'
                    if marker in line:
                        code=line.split(marker,1)[1].strip()
                        if code and len(code)<80: event('approval',code=code)
                if child.wait()!=0: raise RuntimeError('The phone did not approve setup. Create a new device invitation and try again; existing backup credentials were preserved.')
            finally:
                if child.poll() is None: child.terminate();child.wait()
        saved=json.loads(target.read_text())
    host,port=saved['addr'].rsplit(':',1)
    if host not in ('127.0.0.1','localhost') or int(port) not in range(1024,65536):
        raise RuntimeError('The backup receiver must use a private local address.')
    opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    ready=False
    for attempt in range(20):
        try:
            with opener.open('http://127.0.0.1:'+port+'/healthz',timeout=2) as response:
                ready=response.status==200
            if ready: break
        except OSError: pass
        time.sleep(1)
    if not ready: raise RuntimeError('LePan has not started the backup receiver yet. Check the node installation and try again.')
    token=pathlib.Path(saved['token_file']).read_text().strip()
    if not token or len(token)>1024: raise RuntimeError('The saved backup connection needs repair.')
    event('connected',node_id=invitation['node_id'],user_id=invitation['user_id'],remote_port=int(port),token=token)
try:
    setup()
except Exception as error:
    # Only our fixed user-facing messages may cross the connection, never tracebacks/configuration.
    event('error',message=str(error) if isinstance(error,RuntimeError) else 'Could not complete node setup. Existing backups were left in place.')
    sys.exit(1)

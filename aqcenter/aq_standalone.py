
# -*- coding: utf-8 -*-
"""99账号中心 纯 Python 客户端（脱离 App）
用法:
  python aq_standalone.py init
  python aq_standalone.py captcha      # 返回 PNG 保存为 captcha.png
  python aq_standalone.py login 1234   # 用验证码登录
  python aq_standalone.py call 53024 NickNameLoading
"""
import json, ssl, http.client, binascii, struct, time, hashlib, sys, os
from Crypto.Cipher import DES
from Crypto.Util.Padding import pad

BASE = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(BASE, 'aq_session.json')
DP = 659154
DEVICE_CODE = '10270000800001000000121100001dfa1f6b0000000001200000452b000040000000625a4d39515a37743447414438313739373235373735373833300000000000003c4e0df9bd2cb2c548639767047740552e7510e2c008c1032ae1311d88dfa3b5573d1dc40f9b48858db6d447e1cfcc67cf92cc28ceb5ea9f4814cb9a32e7c89f000000000000'
EDNA = '301-fc00c26f8377edce8b4b55c98aa948e6246554580b07563c43b16eb31a664f0a6570d80a6B1FFA1D51ba6aff13923194'

def hreq(body, hdrs):
    conn = http.client.HTTPSConnection('accountapi.99.com', timeout=20, context=ssl.create_default_context())
    conn.request('POST', '/app/Default.ashx', body=body, headers=hdrs)
    r = conn.getresponse(); d = r.read(); conn.close(); return d

def hdrs_for(tsms):
    sign = hashlib.md5(("aq_99_com&channel=NetDragon&versionNo=v1.6.25.281.f0b6563&osType=1&brand=OnePlus&model=OP5929L1&osVersion=10&timeStamp=%d" % tsms).encode()).hexdigest().upper()
    return {'channel':'NetDragon','version':'v1.6.25.281.f0b6563','osType':'1','brand':'OnePlus','model':'OP5929L1','osVersion':'10','User-Agent':'AqCenterCore-1.3.16-40aefdd','abi':'arm64-v8a,armeabi-v7a,armeabi','language':'zh_CN','timeStamp':str(tsms),'sign':sign,'vpn':'0','Content-Type':'application/octet-stream'}

def mkbody(dt, payload, key, sid, dp, ts, tail):
    enc = DES.new(key, DES.MODE_CBC, key).encrypt(pad(payload, 8, 'pkcs7'))
    chex = enc.hex().upper()
    pre = str(1000) + str(dt) + str(0) + str(ts) + sid + str(dp) + str(3)
    sig = hashlib.md5((pre + chex + tail).encode()).hexdigest()
    hdr = struct.pack('<HHH', 1000, dt, 0) + struct.pack('<I', ts) + sid.encode() + struct.pack('<I', dp) + b'\x03'
    return hdr + sig.encode() + chex.encode()

def decresp(raw, key):
    ct = binascii.unhexlify(raw[23:].decode('ascii', 'ignore'))
    pt = DES.new(key, DES.MODE_CBC, key).decrypt(ct[16:]); pt = pt[:-pt[-1]]
    return json.loads(pt.decode('utf-8', 'ignore'))

def send(dt, obj, key, sid, dp, tail):
    ts = int(time.time())
    raw = hreq(mkbody(dt, json.dumps(obj, separators=(',', ':')).encode(), key, sid, dp, ts, tail), hdrs_for(ts * 1000 + 388))
    return decresp(raw, key)

def cmd_init():
    r = send(0xcf09, {"LoginToken":"","SiteFlag":"996","UserCode":"","DeviceCode":DEVICE_CODE,"EDNA":EDNA},
             b'reg91com', '00000000', DP, 'reg91com')
    print("init", r.get('Code'), r.get('SessionId'), r.get('SessionKey'), r.get('SessionHashKey'))
    json.dump(dict(sid=str(r['SessionId']), skey=str(r['SessionKey']), hkey=str(r['SessionHashKey']), dp=DP),
              open(STATE, 'w'))

def load():
    st = json.load(open(STATE)); return st['sid'], st['skey'].encode(), st['hkey'], st['dp']

def cmd_captcha():
    sid, skey, hkey, dp = load()
    r = send(53005, {"Action":"Login","DeviceCode":DEVICE_CODE,"EDNA":EDNA}, skey, sid, dp, hkey)
    print("captcha", r.get('Code'), r.get('Message'))
    if r.get('CheckCode'):
        open(os.path.join(BASE, 'captcha.png'), 'wb').write(bytes.fromhex(r['CheckCode']))
        print("saved captcha.png")

def cmd_login(code):
    sid, skey, hkey, dp = load()
    login = {"AccountName":"billcho2012","Action":"Login","BusinessCode":0,"CheckCode":code,
             "DeviceCode":DEVICE_CODE,"EDNA":EDNA,"LoginToken":"","LoginType":2,
             "MachineCode":'10270000800001000000121100009bee1f6b0000000001200000452b0000400000006763317a4b5739753138546c6b31373937323534383131373830000000000000e79a83bf8683b107d7118a0b591ada5d39e6f49d1abfc77cd063bf67bd57f3dda2d53ae4d33b916977ef4b62c1b3bf2cdde61aa9cdea61afa5d53b2d48e7534d000000000000',"Password":"f2dc6e280b89c370aaa91ed0c0cbebde"}
    r = send(53002, login, skey, sid, dp, hkey)
    print("login", r.get('Code'), r.get('Message'), r.get('UserCode'))

def cmd_call(dt, action):
    sid, skey, hkey, dp = load()
    r = send(int(dt), {"Action":action,"DeviceCode":DEVICE_CODE,"EDNA":EDNA}, skey, sid, dp, hkey)
    print(json.dumps(r, ensure_ascii=False)[:800])

if __name__ == '__main__':
    a = sys.argv[1:]
    if not a: print(__doc__)
    elif a[0] == 'init': cmd_init()
    elif a[0] == 'captcha': cmd_captcha()
    elif a[0] == 'login': cmd_login(a[1] if len(a) > 1 else '')
    elif a[0] == 'call': cmd_call(a[1], a[2])

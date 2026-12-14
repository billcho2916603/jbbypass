# 99账号中心 (com.nd.aqcenter) 独立协议客户端

不依赖 App / frida，纯 Python 复现「99账号中心」Android 1.6.25 的登录与业务接口协议。

## 文件

- `aq_standalone.py` — 独立客户端（init / 验证码 / 登录 / 业务请求）

## 用法

```bash
python aq_standalone.py init      # 20180 → SessionId / SessionKey / SessionHashKey（并存 aq_session.json）
python aq_standalone.py captcha   # 若 init 响应没带 CheckCode，可用 53005 再取一张（20182 + PNG）
python aq_standalone.py login 0282   # 填入验证码图上的 4 位字符 → 20050 登录成功
python aq_standalone.py call 53024 NickNameLoading
python aq_standalone.py call 51001 LastVersion
```

> init 20180 的响应 JSON 里就带 `CheckCode`（PNG 十六进制），直接用那张图识别验证码即可。

## 协议要点

- 接口：`https://accountapi.99.com/app/Default.ashx`（单入口，`Action` 在加密 payload 或 `dataType` 在 header）
- HTTP 头（大小写敏感，勿用 urllib，会改头名）：
  `channel: NetDragon`、`version: v1.6.25.281.f0b6563`、`osType: 1`、`brand: OnePlus`、`model: OP5929L1`、`osVersion: 10`、`User-Agent: AqCenterCore-1.3.16-40aefdd`、`abi: arm64-v8a,armeabi-v7a,armeabi`、`language: zh_CN`、`timeStamp: <ms>`、`sign: <MD5 大写>`、`vpn: 0`
  - `sign = MD5_upper("aq_99_com&channel=NetDragon&versionNo=v1.6.25.281.f0b6563&osType=1&brand=OnePlus&model=OP5929L1&osVersion=10&timeStamp=<ms>")`

- 请求体（23 字节头 + 32 字符签名 + 十六进制密文）：
  ```
  <HHH 1000, dataType, 0> <I timeStamp(秒)> <8B sessionId ascii> <I dynamicPassword> <B encryptType=3>
  + md5hex(32 ascii 小写)
  + DES-CBC(PKCS7) ciphertext 大写 hex
  ```
  签名：
  ```
  sig = md5( str(versionCode)+str(dataType)+str(encodeCharset)+str(timeStamp)
             + sessionId + str(dynamicPassword) + str(encryptType)
             + cipherHex(大写) + tail )
  ```
  `tail = "reg91com"`（init 之前）→ `SessionHashKey`（init 之后一直用）
  DES key = IV = `"reg91com"`（init）→ `SessionKey`（init 返回）

- dataType：
  | dataType | 用途 |
  |---|---|
  | 53014 | GetServerTime |
  | 53001 | init（20180 返回 SessionId/SessionKey/SessionHashKey 及 CheckCode PNG）|
  | 53027 | NDTLS 握手（可选，业务不依赖）|
  | 53005 | 取登录验证码（20182 返回 CheckCode PNG）|
  | 53002 | Login（AccountName / Password(common_confuse hash) / CheckCode / LoginType=2 / DeviceCode / EDNA / MachineCode）|
  | 53024 | NickNameLoading |
  | 51001 | LastVersion |
  | 53040 | Report |
  | 53017 / 53026 / 53015 | LoadGameAuthLogin / LoadDeviceMessage / GetDynamicPasswordStatus |

- 登录后在 `20050` 里得到 UserCode（如 80000000433D66B7），随后业务请求正常（20002 加载用户信息成功 / 20023 加载信息成功）

- 验证码：20182 或 init 20180 的 `CheckCode` 为 PNG hex（130x53，4 位字符，彩色描边/点阵风格）。
  后续账号服务端会按设备限频（`11011 操作过于频繁`），需要冷却；换 `DeviceCode` 前缀/EDNA 可减轻。

## 逆向资料

协议来自对 libaqcenter.so（arm64，易盾加固后 dump）的 IDA 反编译 + frida hook 实测：
- 签名函数 `buildSignature`（0x662e44）：to_string(字段) + cipherHex + tail → md5_32_lower
- `PackageOperator_V1<AqHttpConfig>::pack`：23 字节头 + 签名 + DES-CBC 密文
- 另有可选的 NDTLS（custom TLS1.3 风格）握手：ECDH-P256 + ECDSA P-256 + HKDF-SHA256 派生 encKey/hashKey
  （Q5C：NDTLS 握手不完成也会被业务接口错误代码掩盖，但业务请求实际不校验握手）

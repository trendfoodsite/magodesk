"""Troca o nível H265 fixo da libwebrtc de 4.0 para 4.1.

A libwebrtc m150.7871.07 pede nível 4.0 à placa de vídeo, que recusa 1080p, e a tela cai no processador.
Os hashes garantem que só este arquivo, com só esta troca, passa. Versão nova do motor: conferir de novo.
"""
import hashlib
import sys

ANTES = "5c9c21dd84091f6d2ca826201bc8e9226e17c0b336f08be634331745584fbb44"
DEPOIS = "5519dcc633d8497d3986d88a2149af1a95f05ad1bf7d9f1862cf793234d09714"
# mov r8d, 120 logo antes de SetUINT32(MF_MT_MPEG2_LEVEL, ...)
POSICAO = 0x3C8B7

caminho = sys.argv[1]
with open(caminho, "rb") as f:
    dll = bytearray(f.read())
if hashlib.sha256(dll).hexdigest() != ANTES or dll[POSICAO] != 120:
    sys.exit("libwebrtc.dll diferente da conferida: revisar a troca do nível H265")
dll[POSICAO] = 123
if hashlib.sha256(dll).hexdigest() != DEPOIS:
    sys.exit("a troca do nível H265 não deu o arquivo esperado")
with open(caminho, "wb") as f:
    f.write(dll)
print("nível H265: 4.1")

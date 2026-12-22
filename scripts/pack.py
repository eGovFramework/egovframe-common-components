import struct,pathlib
def chunk(t,d):return t.encode()+struct.pack('>I',len(d)+8)+d
pathlib.Path('Resources/AppIcon.icns').write_bytes(chunk('icns',b''.join(chunk(t,pathlib.Path(f'AppIcon.iconset/icon_{s}x{s}{x}.png').read_bytes()) for s,a,b in [(16,'icp4','ic11'),(32,'icp5','ic12'),(128,'ic07','ic13'),(256,'ic08','ic14'),(512,'ic09','ic10')] for t,x in [(a,''),(b,'@2x')])))

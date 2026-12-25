import subprocess

# Let macOS choose the native encoding for each icon size, including 16/32 pt.
subprocess.run(['/usr/bin/iconutil', '-c', 'icns', '-o', 'Resources/AppIcon.icns',
                'AppIcon.iconset'], check=True)

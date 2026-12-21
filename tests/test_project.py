from pathlib import Path
import unittest, runpy, tempfile, os, subprocess, re, json
from xml.etree import ElementTree

root=Path(__file__).resolve().parents[1]
update=runpy.run_path(str(root/'scripts/configure_tracking.py'))['update_mode']

class Tests(unittest.TestCase):
    def test_runtime_libraries(self):
        root=Path(__file__).resolve().parents[1]
        config=dict(re.findall(r'^REMOLD_(\w+)_VERSION=(\S+)',(root/'config/build.env').read_text(),re.M))
        for os_name,script in [('windows','setup.cmd'),('linux','setup.sh')]:
            text=(root/script).read_text()
            for lib,key in [('core','PROCESSING'),('onnxruntime','ONNXRUNTIME'),('jogl-all','JOGL'),('gluegen-rt','GLUEGEN')]:
                stem=f'{lib}-{config[key]}'
                self.assertIn(stem+'.jar"',text)
                if key in ('JOGL','GLUEGEN'):
                    self.assertIn(f'{stem}-natives-{os_name}-amd64.jar"',text)

    def test_module_resources(self):
        studio=root/'applications/processing/SynKinectStudio'
        data=studio/'data'
        config=(data/'studio/config/config.properties').read_text()
        ids=re.search(r'^studio.modules.enabled=(.+)$',config,re.M).group(1).split(',')
        registered=re.findall(r'public String id\(\)\{return "([^"]+)";\}',(studio/'Modules.pde').read_text())
        self.assertEqual(ids,registered)
        locales={p.name for p in (data/'studio/resources/i18n').glob('*.properties')}
        self.assertIn('en-US.properties',locales)
        for name in ['studio',*ids]:
            files={p.name:p for p in (data/name/'resources/i18n').glob('*.properties')}
            self.assertEqual(set(files),locales,name)
            def keys(path):
                entries=re.findall(r'^([^#!\s=]+)\s*=(.*)$',path.read_text(),re.M)
                self.assertEqual(len(entries),len(dict(entries)),path)
                return set(dict(entries))
            expected=keys(files['en-US.properties'])
            for path in files.values():
                self.assertEqual(keys(path),expected,path)
            if name=='studio':
                for module in ids:
                    self.assertTrue({'module.'+module,'home.'+module}<=expected,module)
            for launcher in ['setup.cmd','setup.sh']:
                self.assertIn('data/'+name+'/resources/i18n/en-US.properties',
                              (root/launcher).read_text().replace('\\','/'))

    def test_dependency_sources(self):
        import hashlib, tarfile, zipfile
        for path in root.rglob('*'):
            if path.relative_to(root).parts[0] in ('tests','third_party','binaries'):
                continue
            if path.suffix.lower() in ('.ps1','.psd1','.sh','.env','.cmd','.cmake','.bat') or path.name=='CMakeLists.txt':
                self.assertNotRegex(path.read_text('utf-8-sig'),r'(?i)github(?:usercontent)?\.com|Repair-WinGetPackageManager|Install-BuildPackage\s+[\x22\x27]Kitware\.CMake',path)
        camera=root/'third_party/Windows-Camera-MediaSource.zip'
        product=root/'drivers/modules/kinect-xbox-360-remold/windows/source/build/Product.psd1'
        self.assertIn(hashlib.sha256(camera.read_bytes()).hexdigest(),product.read_text())
        with zipfile.ZipFile(camera) as z:
            self.assertIsNone(z.testzip())
            self.assertIn('LICENSE',z.namelist())
            self.assertIn('VirtualCameraMediaSource/AugmentedMediaSource.cpp',z.namelist())
        source=root/'third_party/v4l2loopback-0.15.4.tar.gz'
        self.assertIn(hashlib.sha256(source.read_bytes()).hexdigest(),(root/'config/build.env').read_text())
        with tarfile.open(source) as z:
            files={name.partition('/')[2] for name in z.getnames()}
            self.assertTrue({'Makefile','v4l2loopback.c','COPYING'} <= files)

    def test_properties(self):
        for before, after in [
            ('','tracking.mode=rgb\n'),
            ('a=b','a=b\ntracking.mode=rgb\n'),
            ('tracking.mode = depth\ntracking.mode: depth\n','tracking.mode=rgb\n'),
            ('\ufefftracking.mode=depth\r\na=b\r\n','\ufefftracking.mode=rgb\r\na=b\r\n'),
            ('#tracking.mode=x\ntracking.modeX=y\n','#tracking.mode=x\ntracking.modeX=y\ntracking.mode=rgb\n')]:
            with self.subTest(before=before):
                self.assertEqual(update(before,'rgb'),after)
                self.assertEqual(update(after,'rgb'),after)

    def test_documentation(self):
        for doc in root.rglob('*.md'):
            if 'binaries' in doc.relative_to(root).parts:
                continue
            text=doc.read_text('utf-8-sig')
            self.assertEqual(text.count('```')%2,0,doc)
            links=re.findall(r'\]\(([^)]+)\)',text)
            links+=re.findall(r'(?:src|href)="([^"]+)"',text)
            for link in links:
                if re.match(r'[a-zA-Z]+:',link):
                    continue
                name,_,anchor=link.partition('#')
                path=doc.parent/name if name else doc
                with self.subTest(doc=doc,link=link):
                    self.assertTrue(path.exists())
                    if anchor and path.suffix=='.md':
                        titles=re.findall(r'^#+ (.+)',path.read_text('utf-8-sig'),re.M)
                        self.assertIn(anchor,[re.sub(r'[^\w -]','',t.strip().lower()).replace(' ','-') for t in titles])

    def test_version(self):
        version=(root/'VERSION').read_text().strip()
        metadata=json.loads((root/'PROJECT_METADATA.json').read_text())
        product=next((root/'drivers').rglob('Product.psd1')).read_text('utf-8-sig')
        self.assertEqual(version,'1.0')
        self.assertEqual(metadata['release'],1)
        self.assertRegex(product,r"(?m)^\s*VersionQuad\s*=\s*'1\.0\.0\.0'")
        infs=list((root/'drivers').rglob('*.inf'))
        self.assertEqual(len(infs),7)
        for inf in infs:
            values=re.findall(r'(?im)^\s*DriverVer\s*=\s*[^,\n]+,([\d.]+)',inf.read_text('utf-8-sig'))
            self.assertEqual(values,[version+'.0.0'],inf)
        ElementTree.parse(root/'drivers/Version.targets')
        for project in (root/'drivers').rglob('*.vcxproj'):
            imports=ElementTree.parse(project).findall('{*}Import')
            refs=[i.get('Project') for i in imports if i.get('Project','').endswith('Version.targets')]
            self.assertEqual(len(refs),1,project)
            self.assertEqual((project.parent/refs[0].replace('\\','/')).resolve(),root/'drivers/Version.targets')
        for script in ['scripts/linux/BUILD-STUDIO.sh','drivers/modules/kinect-one-remold/linux/BUILD.sh',
                       'drivers/modules/kinect-xbox-360-remold/linux/source/scripts/build.sh']:
            self.assertIn('/VERSION"',(root/script).read_text(),script)
        self.assertEqual(str(metadata['version']),version)
        self.assertEqual(metadata['version_visibility'],'metadata-only')
        self.assertRegex(product,rf"(?m)^\s*Version\s*=\s*'{re.escape(version)}'")

    def test_metadata(self):
        for p in root.rglob('*.json'):
            json.loads(p.read_text('utf-8-sig'))
        for p in root.rglob('*.vcxproj'):
            ElementTree.parse(p)

    @unittest.skipUnless(os.name=='nt','Windows PowerShell required')
    def test_driver_preflight(self):
        with tempfile.TemporaryDirectory(prefix='build test ') as tmp:
            base=Path(tmp)
            def write(path,text):
                dest=base/path
                dest.parent.mkdir(exist_ok=True,parents=True)
                dest.write_text(text,encoding='ascii')
            for name in ['BUILD-DRIVER.cmd','Prepare-Build.ps1']:
                path='scripts/windows/'+name
                write(path,(root/path).read_text())
            write('VERSION','1.0')
            tools=(root/'scripts/windows/Build-Tools.ps1').read_text()
            # Keep real subprocess handling, replace every installer in the fixture.
            write('scripts/windows/Build-Tools.ps1',tools.split('function Get-ApplicationPath')[0]+"""
function Ensure-CMake { Add-Content events cmake; return 'mock-cmake' }
function Install-BuildPackage { throw 'Unexpected installation' }
""")
            write('scripts/windows/Build-Studio.ps1',"""
param([switch]$PrepareOnly)
if(!$PrepareOnly){exit 2}
Add-Content events studio
""")
            native='drivers/modules/kinect-xbox-360-remold/windows/source/build/Ensure-Toolchain.ps1'
            write(native,'Add-Content events native')
            for name in ('kinect-one-remold','kinect-xbox-360-remold'):
                write('drivers/modules/'+name+'/windows/BUILD.cmd','@echo '+name+'>>events\n@exit /b 0\n')
            def run():
                env=dict(os.environ,REMOLD_BUILD_PARENT='1',REMOLD_FULL_BUILD='1')
                return subprocess.run(['cmd.exe','/d','/c',r'scripts\windows\BUILD-DRIVER.cmd'],
                                      cwd=tmp,env=env,capture_output=True,timeout=60)
            # Isolate the runtime probe from the host system.
            path=base/'scripts/windows/Prepare-Build.ps1'
            path.write_text(path.read_text().replace("Join-Path $env:SystemRoot 'System32\\msvcp140_1.dll'","Join-Path $root 'VERSION'"))
            result=run()
            self.assertEqual(result.returncode,0,result)
            events=(base/'events').read_text().splitlines()
            self.assertEqual(events[:3],['native','cmake','studio'])
            self.assertCountEqual(events[3:],['kinect-one-remold','kinect-xbox-360-remold'])
            for code in (13,-1978286075):
                (base/'events').unlink()
                write(native,f'Add-Content events failed\nexit {code}')
                self.assertNotEqual(run().returncode,0)
                self.assertEqual((base/'events').read_text().splitlines(),['failed'])

    @unittest.skipUnless(os.name=='nt','cmd.exe required')
    def test_launcher(self):
        with tempfile.TemporaryDirectory(prefix='studio test ') as tmp:
            base=Path(tmp)
            def write(name,text='stub'):
                p=base/name
                p.parent.mkdir(parents=True,exist_ok=True)
                p.write_text(text)
                return p
            for d in ['applications/processing/SynKinectStudio','drivers/modules']:
                (base/d).mkdir(parents=True)
            write('VERSION')
            for target in ['DRIVER','STUDIO']:
                write('scripts/windows/BUILD-'+target+'.cmd','@echo '+target+'>>build.log\n@exit /b 0\n')
            cmd=(root/'setup.cmd').read_text()
            self.assertNotIn('start "" /D',cmd)
            write('setup.cmd',cmd)
            write('scripts/windows/Setup.ps1',"Add-Content setup.log setup; exit 0")
            app='binaries/windows/applications/SynKinectStudio'
            for name in re.findall(r'^  "((?:%ROOT%|%STUDIO_HOME%)[^"]+)"$',cmd.split('\n:check_artifacts')[1],re.M):
                write(name.replace('%ROOT%','').replace('%STUDIO_HOME%',app))
            write(app+'/SynKinectStudio.exe')
            def run(args):
                return subprocess.run(['cmd.exe','/d','/c','setup.cmd',*args],cwd=tmp,input=b' ',capture_output=True,timeout=25)
            self.assertEqual(run(['--unknown']).returncode,2)
            self.assertEqual(run(['--help']).returncode,0)
            self.assertEqual(run(['--build-only']).returncode,0)
            self.assertFalse((base/'build.log').exists())
            self.assertFalse((base/'setup.log').exists())
            result=run([])
            self.assertTrue((base/'setup.log').exists(),result)
            self.assertEqual(result.returncode,0,result)
            self.assertEqual(run(['--rebuild']).returncode,0)
            self.assertEqual((base/'setup.log').read_text().splitlines(),['setup','setup'])
            (base/'build.log').unlink()
            self.assertEqual(run(['--rebuild','--build-only']).returncode,0)
            self.assertEqual((base/'setup.log').read_text().splitlines(),['setup','setup'])
            write('scripts/windows/Setup.ps1','exit 9')
            self.assertEqual(run([]).returncode,9)
            self.assertEqual((base/'build.log').read_text().splitlines(),['DRIVER','STUDIO'])
            (base/'build.log').unlink()
            core=next((base/app/'app').glob('core-*.jar'))
            core.write_bytes(b'')
            self.assertNotEqual(run(['--build-only']).returncode,0)
            self.assertTrue((base/'build.log').exists())
            core.write_bytes(b'stub')
            (base/'build.log').unlink()
            (base/app/'data/skeleton/movenet.onnx').unlink()
            write('scripts/windows/Setup.ps1','param([switch]$Uninstall) if($Uninstall){exit 7}; exit 1')
            self.assertEqual(run(['--uninstall']).returncode,7)
            self.assertFalse((base/'build.log').exists())
            self.assertEqual(run(['--uninstall','--build-only']).returncode,2)
            self.assertNotEqual(run(['--build-only']).returncode,0)
            self.assertTrue((base/'build.log').exists())

if __name__=='__main__':
    unittest.main(verbosity=2)

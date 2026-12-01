import json
import struct
from test_gateway import GatewayFixture, ROOT


class ProjectAppearanceTests(GatewayFixture):
    def setUp(self):
        super().setUp()
        self.id = 'codex-project'
        self.image = (ROOT / 'examples/project-appearance/project-icons/tacshare.png').read_bytes()

    def appearance(self):
        return self.request('GET', '/api/projects')[1][0].get('appearance', {})

    def update(self, fields=None, image=None, auth=True):
        boundary = 'appearance-unit-test'
        parts = []
        for key, value in (fields or {}).items():
            parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n{value}\r\n'.encode())
        if image is not None:
            parts.extend([f'--{boundary}\r\nContent-Disposition: form-data; name="icon"; filename="icon.png"\r\nContent-Type: image/png\r\n\r\n'.encode(), image, b'\r\n'])
        parts.append(f'--{boundary}--\r\n'.encode())
        return self.request('POST', '/api/projects/' + self.id + '/appearance', b''.join(parts),
                            headers={'Content-Type': 'multipart/form-data; boundary=' + boundary, 'Origin': self.base}, auth=auth)

    def test_hot_reload_default_override_shared_roots_and_reset(self):
        asset = self.data / 'frontend/public/apple-touch-icon.png'
        asset.parent.mkdir(parents=True)
        asset.write_bytes(self.image)
        # Native projects with the same primary directory share appearance.
        settings = self.data / 'project-appearance.json'
        settings.write_text(json.dumps({str(self.data): {'displayName':'Test title','color':'#123456'}}))
        appearance = self.appearance()
        self.assertEqual((appearance['displayName'], appearance['color']), ('Test title', '#123456'))
        self.assertEqual(len(appearance['iconRevision']), 64)
        url = '/api/projects/' + self.id + '/icon'
        self.assertEqual(self.request('GET', url, raw=True)[1], self.image)
        self.assertEqual(self.request('GET', url, raw=True, auth=False)[0], 401)
        self.assertEqual(self.update({'color':'#654321'}, self.image, auth=False)[0], 401)
        self.assertEqual(self.update({'color':'#654321'}, self.image)[0], 204)
        import uuid
        duplicate = self.request('POST', '/api/projects', {'name': 'Alias', 'path': str(self.data), 'requestId': str(uuid.uuid4())})[1]['project']
        other = next(p for p in self.request('GET', '/api/projects')[1] if p['id'] == duplicate['id'])
        self.assertEqual(other['appearance']['color'], '#654321')
        values = json.loads(settings.read_text())[str(self.data)]
        self.assertEqual(values['displayName'], 'Test title')
        uploaded = self.data / 'project-icons' / values['icon']
        self.assertEqual(uploaded.read_bytes(), self.image)
        asset.unlink()
        self.assertEqual(self.request('GET', url, raw=True)[1], self.image)
        self.assertEqual(self.appearance()['color'], '#654321')
        self.assertEqual(self.update({'color':'', 'resetIcon':'true'})[0], 204)
        self.assertEqual(json.loads(settings.read_text())[str(self.data)], {'displayName':'Test title'})
        self.assertFalse(uploaded.exists())
        self.assertEqual(self.request('GET', url, raw=True)[0], 404)

    def test_embedded_png_in_favicon(self):
        data = struct.pack('<HHHBBBBHHII', 0, 1, 1, 192, 192, 0, 0, 1, 32, len(self.image), 22) + self.image
        (self.data / 'favicon.ico').write_bytes(data)
        self.assertEqual(self.request('GET', '/api/projects/' + self.id + '/icon', raw=True)[1], self.image)

    def test_invalid_changes_leave_existing_settings_intact(self):
        self.assertEqual(self.update({'color':'#112233'})[0], 204)
        self.assertEqual(self.update({'color':'bad'})[0], 400)
        self.assertEqual(self.update({'color':'#abcdef'}, b'not an icon')[0], 400)
        self.assertEqual(self.appearance()['color'], '#112233')
        settings = self.data / 'project-appearance.json'
        settings.write_text('broken')
        self.assertEqual(self.update({'color':'#abcdef'})[0], 409)
        self.assertEqual(settings.read_text(), 'broken')

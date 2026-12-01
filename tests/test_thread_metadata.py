from test_gateway import GatewayFixture


class ThreadMetadataTests(GatewayFixture):
    def test_native_rename_persists_without_resuming(self):
        tid = self.create()
        url = '/api/threads/' + tid + '/name'
        before = len(self.calls('thread/resume'))
        self.assertEqual(self.request('PUT', url, {'name':'   '})[0], 400)
        self.assertEqual(self.request('PUT', url, {'name':'  Новый заголовок  '})[0], 204)
        self.assertEqual(self.calls('thread/name/set')[-1]['params'], {'threadId':tid,'name':'Новый заголовок'})
        rows = self.request('GET', '/api/threads')[1]['data']
        self.assertEqual(next(row['name'] for row in rows if row['id'] == tid), 'Новый заголовок')
        self.assertEqual(len(self.calls('thread/resume')), before)

    def test_confirmed_external_owner_releases_without_loading_history(self):
        tid = 'preexisting'
        marker = self.data/'external-writer'
        marker.touch()
        self.assertTrue(self.request('GET', f'/api/threads/{tid}')[1]['externalWriter'])
        owned = lambda: next(row for row in self.request('GET','/api/threads')[1]['data'] if row['id']==tid)['externalWriter']
        self.assertTrue(owned())
        reads = len(self.calls('thread/items/list'))
        self.assertTrue(self.request('GET', f'/api/threads/{tid}/control')[1]['externalWriter'])
        marker.unlink()
        self.assertFalse(self.request('GET', f'/api/threads/{tid}/control')[1]['externalWriter'])
        self.assertEqual(len(self.calls('thread/items/list')), reads)
        self.assertFalse(owned())

    def test_archive_cache_check_returns_only_requested_archived_ids(self):
        first, second = self.create(), self.create()
        import uuid
        self.request('POST', '/api/threads/'+first+'/archive', {'requestId':str(uuid.uuid4())})
        self.assertEqual(self.request('POST','/api/threads/archive-status',{'threadIds':[first,second]})[1],[first])
        self.assertEqual(self.request('POST','/api/threads/archive-status',{'threadIds':[second]})[1],[])

"""Completion delivery contracts against the real HTTP/SSE gateway."""
import contextlib
import datetime
import http.client
import json
import os
import subprocess
import urllib.parse
import uuid

from test_gateway import COMMAND, GatewayFixture


class NotificationTests(GatewayFixture):
    def batch(self, baseline=None):
        path = "/api/notifications"
        if baseline is not None:
            path += "?" + urllib.parse.urlencode({"epoch": baseline["epoch"], "after": baseline["cursor"]})
        code, data, _ = self.request("GET", path)
        self.assertEqual(code, 200)
        return data

    @contextlib.contextmanager
    def stream(self, baseline=None, last_id=None):
        path = "/api/notifications/events"
        if baseline is not None:
            path += "?" + urllib.parse.urlencode({"epoch": baseline["epoch"], "after": baseline["cursor"]})
        headers = {"Authorization": "Bearer " + self.token}
        if last_id is not None:
            headers["Last-Event-ID"] = last_id
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        connection.request("GET", path, headers=headers)
        response = connection.getresponse()
        self.assertEqual(response.status, 200)
        self.assertTrue(response.getheader("Content-Type").startswith("text/event-stream"))

        def event():
            result = {}
            while True:
                line = response.readline().decode().rstrip("\r\n")
                if not line:
                    if result:
                        result["data"] = json.loads(result["data"])
                        return result
                    self.fail("Notification stream ended before an event")
                key, value = line.split(":", 1)
                result[key] = value.strip()
        try:
            yield event
        finally:
            response.close()
            connection.close()

    def restart(self):
        self.proc.terminate()
        self.proc.wait(5)
        self.proc = subprocess.Popen(COMMAND, env={**os.environ, "CODEXLINK_DATA": str(self.data)}, stdout=self.log, stderr=subprocess.STDOUT)
        self.until(lambda: self.request("GET", "/api/status")[1].get("gateway") == "ready")
        self.assertEqual(self.request("POST", "/api/runtime/start")[0], 200)

    def test_notification_baseline_live_delivery_and_replay_are_private(self):
        baseline = self.batch()
        self.assertEqual(baseline["items"], [])
        self.assertTrue(baseline["reset"])
        with self.stream() as event:
            ready = event()
            self.assertEqual(ready["event"], "ready")
            tid = self.create()
            self.assertEqual(self.request("PUT", f"/api/threads/{tid}/name", {"name":"Проверка цвета"})[0], 204)
            self.send(tid, "private-prompt-marker")
            notice = event()
            self.assertEqual(notice["event"], "task")
            self.assertEqual(notice["data"]["threadId"], tid)
            self.assertEqual(notice["data"]["status"], "completed")
            self.assertEqual(notice["data"]["preview"], "Codex fixture project · Проверка цвета")
            self.assertNotIn("private-prompt-marker", json.dumps(notice, ensure_ascii=False))
            completed = event()
            self.assertEqual(completed["event"], "ready")
        self.assertEqual(self.batch()["items"], [])  # first enable never floods old completions
        with self.stream(last_id=ready["id"]) as event:
            self.assertEqual(event()["data"]["id"], notice["data"]["id"])
            self.assertEqual(event()["event"], "ready")
        self.assertEqual(self.batch(completed["data"])["items"], [])

    def test_notification_labels_use_workspace_project_alias_and_latest_chat_name(self):
        (self.data / 'project-appearance.json').write_text(json.dumps({str(self.data): {'displayName':'Моя палитра'}}))
        tid = self.request('POST','/api/threads',{'path':str(self.data)})[1]['thread']['id']
        with self.stream() as event:
            baseline = event()
            self.send(tid, 'notification-failed')
            failed = event()['data']
            self.assertEqual(failed['status'], 'failed')
            self.assertEqual(failed['preview'], 'Моя палитра · Чат без названия')
        self.request('PUT', f'/api/threads/{tid}/name', {'name':'Новое имя'})
        with self.stream(last_id=baseline['id']) as event:
            self.assertEqual(event()['data']['preview'], 'Моя палитра · Новое имя')
        self.until(lambda: self.batch()['durable'])
        self.assertNotIn('Новое имя', (self.data / 'notifications.json').read_text(encoding='utf8'))

    def test_list_question_icon_survives_notice_eviction_and_clears_after_last_answer(self):
        tid = self.create()
        def indicator():
            rows = self.request('GET', '/api/threads')[1]['data']
            return next(row['hasPendingQuestion'] for row in rows if row['id'] == tid)
        baseline = self.batch()
        self.assertFalse(indicator())
        self.send(tid, 'async questions')
        self.until(lambda: len([n for n in self.batch(baseline)['items'] if n['status']=='question']) == 2)
        notices = [n for n in self.batch(baseline)['items'] if n['status']=='question']
        self.assertTrue(indicator())
        for index, n in enumerate(notices):
            if index == 1:
                other = self.create()
                self.send(other, 'notification-burst')
                self.until(lambda: self.batch()['cursor'] >= 260)
                self.assertTrue(indicator())
            reply = '<send_user_message_question_reply>' + json.dumps({'questionItemId':n['questionId'], 'question':'q', 'answer':'reply'}) + '</send_user_message_question_reply>'
            self.request('POST', f'/api/threads/{tid}/input/immediate', {'requestId':str(uuid.uuid4()), 'text':reply})
            self.until(lambda: any(r['questionId']==n['questionId'] for r in self.batch(baseline)['items'] if r['status']=='resolved'))
            self.assertEqual(indicator(), index < len(notices)-1)

    def test_manual_async_dismissal_is_per_question_durable_and_does_not_send_an_answer(self):
        tid = self.create()
        base = f'/api/threads/{tid}'
        baseline = self.batch()
        self.send(tid,'async questions')
        self.until(lambda:len(self.request('GET',base)[1]['pendingQuestionReminders'])==2)
        keys = [r['id'] for r in self.request('GET',base)[1]['pendingQuestionReminders']]
        with self.ws() as events:
            self.assertEqual(self.request('POST',base+'/questions/dismiss',{'questionId':keys[0]})[0],204)
            while True:
                event = json.loads(events.recv(timeout=3))
                if event.get('method')=='thread/question/dismissed':break
            self.assertEqual(event['params']['questionId'],keys[0])
            self.assertTrue(event['params']['hasPendingQuestion'])
        self.assertEqual(self.request('POST',base+'/questions/dismiss',{'questionId':keys[0]})[0],204)
        self.assertEqual([q['id'] for q in self.request('GET',base)[1]['pendingQuestionReminders']],keys[1:])
        self.assertEqual(self.request('POST',base+'/questions/dismiss',{'questionId':keys[1]})[0],204)
        # Cards recovered from history can predate the gateway's notification journal.
        old = '["request_user_input_async","historical",3]'
        self.assertEqual(self.request('POST',base+'/questions/dismiss',{'questionId':old})[0],204)
        self.assertEqual(set(self.request('GET',base)[1]['dismissedQuestionIds']),set(keys+[old]))
        self.assertEqual(self.calls('turn/steer'), [])
        self.assertEqual(len(self.calls('turn/start')),1)
        self.assertEqual([r['status'] for r in self.batch(baseline)['items']],['resolved','resolved'])
        self.restart()
        store=json.loads((self.data/'dismissed-questions.json').read_text())
        self.assertEqual(set(store[tid]),set(keys+[old]))
        # This fixture has a stable external thread id across runtime restarts.
        other='/api/threads/outside'
        self.assertNotIn(old,self.request('GET',other)[1]['dismissedQuestionIds'])
        self.assertEqual(self.request('POST',other+'/questions/dismiss',{'questionId':old})[0],204)
        self.restart()
        self.assertIn(old,self.request('GET',other)[1]['dismissedQuestionIds'])

    def test_notification_duplicate_and_interrupted_turns_do_not_alert_twice(self):
        baseline = self.batch()
        tid = self.create()
        self.send(tid, "notification-duplicate")
        self.until(lambda: self.batch(baseline)["cursor"] == 1)
        self.send(tid, "notification-interrupted")
        self.until(lambda: self.request("GET", f"/api/threads/{tid}")[1].get("activeTurnId") is None)
        self.send(tid, "notification-failed")
        self.until(lambda: self.batch(baseline)["cursor"] == 2)
        rows = self.batch(baseline)["items"]
        self.assertEqual([n["status"] for n in rows], ["completed", "failed"])
        self.assertEqual(len({n["id"] for n in rows}), 2)

    def test_notification_cursor_and_history_survive_gateway_restart(self):
        baseline = self.batch()
        self.send(self.create())
        self.until(lambda: self.batch(baseline)["cursor"] == 1)
        self.restart()
        restored = self.batch(baseline)
        self.assertEqual(restored["epoch"], baseline["epoch"])
        self.assertEqual(restored["cursor"], 1)
        self.assertEqual(len(restored["items"]), 1)
        self.assertTrue(restored["durable"])
        self.assertEqual(self.batch(restored)["items"], [])

    def test_notification_retention_is_bounded_and_reports_delivery_gap(self):
        baseline = self.batch()
        self.send(self.create(), "notification-burst")
        self.until(lambda: self.batch(baseline)["cursor"] == 271)
        batch = self.batch(baseline)
        self.assertEqual(len(batch["items"]), 256)
        self.assertTrue(batch["gap"])
        self.assertEqual(batch["items"][0]["sequence"], 16)
        self.assertEqual(batch["items"][-1]["sequence"], 271)

    def test_notification_expired_history_and_changed_epoch_are_explicit(self):
        baseline = self.batch()
        self.send(self.create())
        self.until(lambda: self.batch(baseline)["cursor"] == 1)
        self.proc.terminate()
        self.proc.wait(5)
        journal = json.loads((self.data / "notifications.json").read_text())
        journal["items"][0]["completedAt"] = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=8)).isoformat()
        (self.data / "notifications.json").write_text(json.dumps(journal))
        self.restart()
        expired = self.batch(baseline)
        self.assertTrue(expired["gap"])
        self.assertEqual(expired["items"], [])
        changed = self.batch({"epoch": "previous-server", "cursor": 1})
        self.assertTrue(changed["reset"])
        self.assertTrue(changed["gap"])
        self.assertEqual(changed["items"], [])

    def test_notification_corrupt_journal_resets_epoch_without_breaking_startup(self):
        baseline = self.batch()
        self.send(self.create())
        self.until(lambda: self.batch(baseline)["cursor"] == 1)
        old = self.batch(baseline)
        self.proc.terminate()
        self.proc.wait(5)
        (self.data / "notifications.json").write_text(json.dumps({"epoch": old["epoch"], "cursor": 1, "items": None}))
        self.restart()
        restored = self.batch(old)
        self.assertNotEqual(restored["epoch"], old["epoch"])
        self.assertTrue(restored["gap"])
        self.assertTrue(restored["reset"])
        self.assertFalse(restored["durable"])
        self.send(self.create())
        self.until(lambda: self.batch()["durable"])
        self.assertEqual(self.batch()["cursor"], 1)

    def test_notification_endpoints_require_authentication_and_valid_cursor(self):
        for path in ["/api/notifications", "/api/notifications/events"]:
            self.assertEqual(self.request("GET", path, auth=False)[0], 401)
            self.assertEqual(self.request("GET", path, headers={"Origin": "https://wrong.example"})[0], 403)
            self.assertEqual(self.request("GET", path + "?after=-1")[0], 400)
            self.assertEqual(self.request("GET", path + "?after=broken")[0], 400)
        self.assertEqual(self.request("GET", "/api/notifications/events", headers={"Last-Event-ID": "invalid"})[0], 400)

    def test_native_question_preview_click_identity_and_answer_cancellation(self):
        baseline = self.batch()
        tid = self.create()
        with self.stream(baseline) as event:
            self.assertEqual(event()['event'], 'ready')
            self.send(tid, 'questions')
            notice = event()
            self.assertEqual(notice['event'], 'question')  # old clients safely ignore this new event kind
            item = notice['data']
            self.assertEqual((item['threadId'], item['status']), (tid, 'question'))
            self.assertTrue(item['preview'].startswith('Codex fixture project · Чат без названия\n'))
            self.assertIn('Как выполнить задачу?', item['preview'])
            self.assertIn('Какую платформу проверить первой?', item['preview'])
            self.assertNotIn('Введите тестовый личный ответ', item['preview'])
            self.assertIn('Личный вопрос', item['preview'])
            request = self.until(lambda: self.request('GET', '/api/approvals')[1])[0]
            self.assertEqual(item['questionId'], 'native:' + request['id'])
            result = {'answers': {name: {'answers': [answer]} for name, answer in
                      [('mode', 'Поэтапно (рекомендуется)'), ('scope', 'Телефон'), ('secret', 'private-answer-marker')]}}
            self.assertEqual(self.request('POST', '/api/approvals/' + request['id'], {'result': result})[0], 204)
            self.until(lambda: any(n['status'] == 'resolved' for n in self.batch(baseline)['items']))
            rows = self.batch(baseline)['items']
            self.assertFalse(self.batch(baseline)['gap'])
            self.assertFalse(any(n['status'] == 'question' for n in rows))
            resolved = next(n for n in rows if n['status'] == 'resolved')
            self.assertEqual(resolved['questionId'], item['questionId'])
            self.assertNotIn('preview', resolved)
            self.assertNotIn('private-answer-marker', json.dumps(rows))
        self.until(lambda: self.batch()['durable'])
        journal = (self.data / 'notifications.json').read_text()
        self.assertNotIn('private-answer-marker', journal)
        self.assertNotIn('Введите тестовый личный ответ', journal)

    def test_async_question_partial_other_client_reply_and_duplicate_do_not_realert(self):
        baseline = self.batch()
        tid = self.create()
        self.send(tid, 'async questions duplicate')
        notices = self.until(lambda: self.batch(baseline)['items'])
        self.assertEqual(len(notices), 2)
        self.assertEqual([n['preview'] for n in notices], ['Какой стиль интерфейса нужен?', 'Есть другие требования?'])
        first, second = notices
        reply = '<send_user_message_question_reply>' + json.dumps([{
            'questionItemId': first['questionId'], 'question': 'Какой стиль интерфейса нужен?', 'answer': 'private-async-answer'}]) + '</send_user_message_question_reply>'
        path = f"/api/threads/{tid}/turns/{first['turnId']}/steer"
        self.assertEqual(self.request('POST', path, {'requestId': str(uuid.uuid4()), 'text': reply})[0], 200)
        rows = self.until(lambda: [n for n in self.batch(baseline)['items'] if n['status'] == 'resolved'])
        self.assertEqual([n['questionId'] for n in rows], [first['questionId']])
        self.assertEqual([n['questionId'] for n in self.batch(baseline)['items'] if n['status'] == 'question'], [second['questionId']])
        self.assertNotIn('private-async-answer', json.dumps(self.batch(baseline)))
        self.until(lambda: self.request('GET', f'/api/threads/{tid}')[1]['activeTurnId'] is None)
        # A later turn can answer the remaining question; ordinary text does not.
        self.send(tid, 'ordinary reply mentioning ' + second['questionId'])
        self.until(lambda: self.request('GET', f'/api/threads/{tid}')[1]['activeTurnId'] is None)
        self.assertEqual(len([n for n in self.batch(baseline)['items'] if n['status'] == 'question']), 1)
        reply = '<send_user_message_question_reply>' + json.dumps({'questionItemId': second['questionId'], 'question': 'Есть другие требования?', 'answer': 'none'}) + '</send_user_message_question_reply>'
        self.send(tid, reply)
        self.until(lambda: not any(n['status'] == 'question' for n in self.batch(baseline)['items']))

    def test_question_preview_is_bounded_and_native_restart_clears_stale_request(self):
        baseline = self.batch()
        self.send(self.create(), 'questions long preview')
        notice = self.until(lambda: self.batch(baseline)['items'])[0]
        self.assertEqual(len(notice['preview']), 240)
        self.assertTrue(notice['preview'].endswith('…'))
        self.restart()
        rows = self.batch(baseline)['items']
        self.assertEqual([(n['status'], n['questionId']) for n in rows], [('resolved', notice['questionId'])])

    def test_async_pending_question_survives_restart_and_archive_cancels(self):
        baseline = self.batch()
        tid = self.create()
        self.send(tid, 'async questions')
        original = self.until(lambda: self.batch(baseline)['items'])
        self.restart()
        self.assertEqual(self.batch(baseline)['items'], original)
        # The fixture restarts with empty conversations; a live archive is
        # verified separately without fabricating persistence in fake Codex.
        tid = self.create()
        self.send(tid, 'async questions')
        self.until(lambda: any(n['threadId'] == tid for n in self.batch(baseline)['items']))
        self.assertEqual(self.request('POST', f'/api/threads/{tid}/archive', {'requestId':str(uuid.uuid4())})[0], 200)
        current = [n for n in self.batch(baseline)['items'] if n['threadId'] == tid]
        self.assertEqual([n['status'] for n in current], ['resolved', 'resolved'])

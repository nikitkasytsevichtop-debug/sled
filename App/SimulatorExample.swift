#if DEBUG && targetEnvironment(simulator)
    import AVFoundation
    import Domain
    import Storage

    // An isolated UI fixture. No microphone, model downloads, sign-in or inference.
    enum SimulatorExample {
        static func install(in vault: Vault) async throws {
            var sample = Memo()
            sample.title = "План выставки"
            sample.source = "Тест интерфейса"
            sample.status = "Пример · тестовые данные"
            sample.lines = [
                Line("s1", 0, 5, "Для выставки оставляем малый зал. Вход со двора.", 1),
                Line("s2", 5, 11, "Хорошо. Я отправлю план зала в пятницу.", 2),
                Line("s3", 11, 15, "А кто встретит гостей у входа?", 1),
            ]
            sample.spoken = true
            sample.voices = true
            sample.revision = 1
            let example = """
                {"schemaVersion":1,"title":"План выставки",
                "summary":[{"text":"Для выставки выбрали малый зал со входом со двора.","refs":["s1"]}],
                "topics":[{"id":"hall","title":"Выбор зала","text":"Договорились о малом зале. План будет в пятницу.","refs":["s1","s2"],"related":[]},
                {"id":"guests","title":"Встреча гостей","text":"Пока неясно, кто встретит гостей.","refs":["s3"],"related":["hall"]}],
                "decisions":[{"text":"Оставить малый зал.","refs":["s1"]}],
                "tasks":[{"text":"Отправить план зала","owner":"Собеседник 2","dueText":"в пятницу","refs":["s2"]}],
                "questions":[{"text":"Кто встретит гостей у входа?","refs":["s3"]}]}
                """
            let report = try JSONDecoder().decode(Report.self, from: Data(example.utf8)).checked(sample.lines)
            sample.result = ResultStamp(report, "Пример без ИИ", 1)
            let dir = vault.folder(sample.id)
            try protectedFolder(dir)
            let url = dir.appendingPathComponent("0.caf")
            try silence(url)
            sample.parts = [try AudioFiles.inspect(url)]
            try sample.validate()
            try await vault.save(sample)
        }
        private static func silence(_ url: URL) throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240000)!
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
    }
#endif

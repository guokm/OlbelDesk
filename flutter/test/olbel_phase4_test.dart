import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Phase 4 JobProgress clamp, ETA & localized count', () {
    test('clamps percent to [0, 1] and computes human-readable Chinese ETA', () {
      final job = JobProgress()
        ..type = JobType.transfer
        ..state = JobState.inProgress
        ..recvJobRes = true
        ..totalSize = 1000
        ..finishedSize = 1500
        ..speed = 100;
      expect(job.percent, 1.0);
      expect(job.percentText, '100%');
      expect(job.etaText, '');

      job.finishedSize = 400;
      job.speed = 100;
      expect(job.percent, 0.4);
      expect(job.etaText, '剩余 6 秒');

      job.totalSize = 10000;
      job.finishedSize = 1000;
      job.speed = 100;
      expect(job.etaText, '剩余 1 分 30 秒');
    });

    test('avoids 0/0 files for single file transfer', () {
      final job = JobProgress()
        ..type = JobType.transfer
        ..state = JobState.inProgress
        ..recvJobRes = true
        ..fileCount = 0
        ..fileNum = 0
        ..totalSize = 2048
        ..finishedSize = 1024;
      expect(job.getStatus(), contains('0/1 个文件'));
      job.fileNum = 0;
      job.finishedSize = 2048;
      expect(job.getStatus(), contains('1/1 个文件'));
    });
  });
}

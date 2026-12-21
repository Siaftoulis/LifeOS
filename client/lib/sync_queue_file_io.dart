// Legacy outbox location from builds before the Drift `sync_queue` table.
// Only read once by ApiClient.initQueue(), then deleted. Nothing writes here.
import 'dart:io';

File syncQueueFile() => File('${Directory.systemTemp.path}/sync_queue.json');

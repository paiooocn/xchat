typedef AgentJson = Map<String, dynamic>;

enum AgentRole { global, work, child }

enum WorkStatus {
  queued,
  running,
  waitingApproval,
  waitingInput,
  waitingResource,
  paused,
  interrupted,
  completed,
  failed,
  cancelled,
}

/// Read-only views of a committed workspace snapshot.
abstract class AgentRecord {
  AgentRecord(AgentJson data) : fields = Map.unmodifiable(data);
  final AgentJson fields;
  String get id => fields['id'] as String;
}

class WorkProject extends AgentRecord {
  WorkProject(super.data);
  String get name => fields['name'] as String;
  String get root => fields['root'] as String;
  String get canonical => fields['canonical'] as String;
  int get version => fields['version'] as int;
  bool get linked => fields['linked'] as bool;
  bool get managed => fields['workspaceType'] == 'managed';
  bool get needsReauthorization => fields['needsReauthorization'] == true;
}

class WorkTask extends AgentRecord {
  WorkTask(super.data);
  String get projectId => fields['projectId'] as String;
  String get goal => fields['goal'] as String;
  String get constraints => fields['constraints'] as String;
  String get root => fields['root'] as String;
  String get sessionId => fields['sessionId'] as String;
  WorkStatus get status => WorkStatus.values.byName(fields['status'] as String);
  bool get needsEffectReview => (status == WorkStatus.interrupted || status == WorkStatus.paused) &&
      (fields['exportFile'] != null || fields['runId'] != null &&
       (fields['writeAttemptRun'] == fields['runId'] || fields['externalEffectRun'] == fields['runId']));
  bool get active => ![
    WorkStatus.completed,
    WorkStatus.failed,
    WorkStatus.cancelled,
  ].contains(status);
}

class AgentSessionLink extends AgentRecord {
  AgentSessionLink(super.data);
  AgentRole get role => AgentRole.values.byName(fields['role'] as String);
  String? get taskId => fields['workTaskId'] as String?;
  String? get parent => fields['parent'] as String?;
  String? get previous => fields['previous'] as String?;
}

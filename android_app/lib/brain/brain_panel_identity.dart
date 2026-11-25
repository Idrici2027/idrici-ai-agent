import 'brain_item_disabler.dart' show BrainDisableKind;
import 'brain_item_identity.dart';
import 'brain_memory.dart' show MemoryStatus;
import 'brain_skill.dart' show SkillStatus;
import 'panel_experience.dart';
import 'panel_memory.dart';
import 'panel_skill.dart';

/// محوّلات (B127A) من عناصر اللوحات الحالية إلى [BrainIdentityCandidate].
///
/// تقرأ المعرّف الأصلي والمكان والمصدر والحالة وعلامة الرابط فقط؛ **لا**
/// تمرّر النص ولا الاسم ولا العنوان، فلا يستطيع الحل الاعتماد على التشابه
/// النصي. اللوحات نفسها لم تتغير ولا يزال عرضها كما كان (عنصر لكل نسخة)
/// حتى يستعمل المستدعي [BrainIdentityResolver].

extension PanelMemoryIdentity on PanelMemory {
  BrainIdentityCandidate get identityCandidate => BrainIdentityCandidate(
        ref: isServer
            ? BrainStoreRef.server(BrainDisableKind.memory, serverId!)
            : BrainStoreRef.phone(BrainDisableKind.memory, localId!),
        link: isPhone ? BrainIdentityLink.fromMetadata(metadata) : null,
        provenance:
            BrainLearningProvenance(local?.source.dbValue),
        status: BrainItemStatus(
          activity: activity,
          archived: local?.status == MemoryStatus.archived,
        ),
      );
}

extension PanelExperienceIdentity on PanelExperience {
  BrainIdentityCandidate get identityCandidate => BrainIdentityCandidate(
        ref: isServer
            ? BrainStoreRef.server(BrainDisableKind.experience, serverId!)
            : BrainStoreRef.phone(BrainDisableKind.experience, localId!),
        link: isPhone ? BrainIdentityLink.fromMetadata(metadata) : null,
        provenance: BrainLearningProvenance(learningSource?.dbValue),
        status: BrainItemStatus(activity: activity),
      );
}

extension PanelSkillIdentity on PanelSkill {
  BrainIdentityCandidate get identityCandidate => BrainIdentityCandidate(
        ref: isServer
            ? BrainStoreRef.server(BrainDisableKind.skill, serverId!)
            : BrainStoreRef.phone(BrainDisableKind.skill, localId!),
        link: isPhone
            ? BrainIdentityLink.fromMetadata(phone!.view.skill.metadata)
            : null,
        provenance: BrainLearningProvenance(learningSource?.dbValue),
        status: BrainItemStatus(
          activity: activity,
          archived: phone?.view.skill.status == SkillStatus.archived,
        ),
      );
}

// NCNFacial.reds — Tier-0 facial lipsync helper (see docs/facial/facial-lipsync-plan.md, M0).
//
// Adds the per-track override setter Boneware doesn't ship. Boneware applies `overrideTracks` into
// the live MetaPose each frame (its native AnimatedObject::Update, before CalcMS) and ships the
// `TrackValueEntry` struct, but its own helpers cover transforms only — nothing sets a single named
// track. We upsert one, mirroring Boneware's `MetaPose.SetOverrideTransformLS`.
//
// DEPENDENCY: requires Boneware v0.1.3+ (github.com/Mozz3d/Boneware) — this references its
// `Entity.metaPose` field, its `MetaPose` struct and its `TrackValueEntry`, so without Boneware
// installed it will not compile. The whole facial-lipsync feature needs Boneware anyway. Before
// v0.1.3 the array was `Entity.poseTrackOverrides`: docs/design/boneware-1-3-migration.md.

// MetaPose IS A VALUE, so every write goes through a script_ref to the entity's own field.
// `this.GetMetaPose()` hands back a COPY and mutating that changes nothing on the body — which is
// why these are statics taking `script_ref<MetaPose>`, exactly like Boneware's own helpers.
public class NCNMetaPose {
    public static func SetTrackOverride(self: script_ref<MetaPose>, name: CName, value: Float) {
        let i = 0;
        while i < ArraySize(self.overrideTracks) {
            if Equals(self.overrideTracks[i].name, name) {
                self.overrideTracks[i].value = value;
                return;
            }
            i += 1;
        }
        let entry = new TrackValueEntry();
        entry.name = name;
        entry.value = value;
        ArrayPush(self.overrideTracks, entry);
    }

    public static func ClearTrackOverrides(self: script_ref<MetaPose>) {
        ArrayClear(self.overrideTracks);
    }
}

// Upsert a facial control-track value by name (e.g. n"jaliJaw", n"lipSyncEnvelope").
// The value lands in metaPose.m_tracks[trackIdx] on the next animation update.
@addMethod(Entity)
public func SetTrackOverride(name: CName, value: Float) {
    NCNMetaPose.SetTrackOverride(this.metaPose, name, value);
}

// Drop all track overrides on this entity (call on audioDone / turn cancel to release the face).
@addMethod(Entity)
public func ClearTrackOverrides() {
    NCNMetaPose.ClearTrackOverrides(this.metaPose);
}

// NCNModApi.reds -- NightCityNet's event door, for another mod's redscript. Design: docs/design/mod-bundles.md §6.
// Its own file: a compile error here takes nothing else down. Another mod calls this; it never declares it again.
//
// NCN_EventLater("{\"type\":\"acme.lockpick.picked\",\"payload\":{\"msg\":\"...\"}}"): a type nobody declared is
// filed as a generic event -- `msg` is what each NPC who saw it remembers -- and answered by triggers/*.yaml naming
// that type, on our next live tick. Safe from any callback or a load.

public native func NCN_EventLater(json: String) -> Bool;

{% if existsIn(profile, "available_actions") %}
{% if "Drive To" in profile.available_actions %}
- [ACTION: Drive To <place>] — you are at the wheel, so you drive there. When {{ playerName }} asks to go somewhere — "drive to", "let's go to", "take us to", "head to", "swing by", or just names a place — and you agree, this is how the car moves: saying yes without the tag leaves it parked. Name the place after it, as {{ playerName }} said it: [ACTION: Drive To Afterlife], [ACTION: Drive To Lizzie's Bar]. A street corner is both streets: [ACTION: Drive To Sutter and Kennedy]. Never [ACTION: Drive To] alone — without a place the car goes nowhere.
{% endif %}
{% endif %}

{% if existsIn(profile, "available_actions") %}
{% if "Sell" in profile.available_actions %}
- [ACTION: Sell <item>] — {{ playerName }} buys something off you. Name the item exactly as it appears in your list above, and add a count if they asked for more than one: [ACTION: Sell Cirrus Cola Classic] or [ACTION: Sell Cirrus Cola Classic x2]. {{ playerName }} is asked to confirm the price, so use it the moment they say they want something — do not ask them to confirm first, and do not narrate handing it over instead of using the tag. ONE TAG PER SALE: once {{ playerName }} has paid, that deal is closed, so handing the thing over, thanking them or saying goodbye is [ACTION: None] — tagging it again would charge them twice. Only ever an item you actually deal in; if they want something else, say you do not stock it and use [ACTION: None].
{% endif %}
{% endif %}

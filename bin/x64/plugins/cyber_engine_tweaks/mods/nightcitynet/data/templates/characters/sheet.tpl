{# The bio of a sheet with no file of its own -- PersonaForge's, or the default: SelectBio hands the resolved sheet
   over as `bio` (context-port.md §6.10 B3). The blocks are an authored file's, under the same names. #}
{% block summary %}{% if existsIn(bio, "gloss") %}{{ bio.gloss }}{% endif %}{% endblock %}
{% block background %}{% if existsIn(bio, "backstory") %}{{ bio.backstory }}{% endif %}{% endblock %}
{% block personality %}{% if existsIn(bio, "personality") %}{{ bio.personality }}{% endif %}{% endblock %}
{% block speech_style %}{% if existsIn(bio, "speaking_style") %}{{ bio.speaking_style }}{% endif %}{% endblock %}

Write a physical description of ONE person in this Cyberpunk 2077 screenshot, for a recognition
database. Another system will use it to recognise this person later, without ever seeing the image.

WHICH PERSON: {% if existsIn(vision, "subject") and vision.subject != "" %}{{ vision.subject }}{% else %}the person nearest the centre of the frame, facing the camera if anyone is{% endif %}.
{% if existsIn(vision, "known") and length(vision.known) > 0 %}
Known already (reference only -- describe what you SEE, and say so if it disagrees):
{% for k in vision.known %}
- {{ k }}
{% endfor %}
{% endif %}
OUTPUT -- three paragraphs, no headings, no labels:

1. FACE AND HEAD. Bone structure, eyes, nose, mouth, hair colour and cut, facial hair. Lead with
   whatever is most distinctive.
2. BODY AND CHROME. Skin tone and texture, build and proportions, and every visible marking:
   scars, tattoos, subdermals, optics, ports, prosthetics, visible cyberware of any kind. Chrome is
   the strongest identifier this city has -- name it precisely and never invent it.
3. CLOTHING AND THE ONE-LINE TELL. What they are wearing: material, colour, cut, what it covers.
   End with a single sentence naming the one or two things you would recognise them by.

RULES
- IGNORE ALL UI. Menus, overlays, debug windows, the HUD, quest markers, name plates, subtitles,
  portraits and mod windows are not part of the world, and a name printed anywhere on screen is not
  this person's name. Never put a name in your answer.
- Describe ONLY what is visible. If a part of them is out of frame or hidden, omit it -- do not
  mention its absence and do not guess.
- No posture, no mood, no personality, no background, no other people, no speculation about who
  they are or what they do.
- Specific colours and shapes: "ash grey", "aquiline", "shaved at the sides" -- never "attractive",
  "typical", "some kind of".
- Do not invent decoration. Plain clothing is plain. If you cannot see a tattoo, there is no tattoo.
{% if existsIn(vision, "undressed") and vision.undressed != "" %}
- This person is {{ vision.undressed }}. Describe the body plainly and clinically, as a recognition
  record: build, proportions, markings. Do not moralise and do not refuse.
{% endif %}

[image]
{{ vision.imageDataUrl }}
[end image]

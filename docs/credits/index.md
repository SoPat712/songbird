---
layout: page
title: Music in Songbird's pictures
heading: Music in the pictures
description: The albums shown on this website and in the pictures of Songbird, with their musicians and licenses.
lede: The covers, songs and lyrics on this site are real. These musicians let anyone use them.
permalink: /credits/
---

The covers are shown smaller than the originals, and the backgrounds are blurred from their colors. The musicians have
nothing to do with Songbird and don't endorse it.

<ul class="albums">
{%- for album in site.data.albums %}
<li><img src="{{ '/images/covers/' | append: album.cover | append: '.webp' | relative_url }}" width="144" height="144" alt="" loading="lazy" decoding="async">
<p><a href="{{ album.page }}">{{ album.album | smartify }}</a><span>{{ album.artist | smartify }}, {{ album.year }}{% if album.artwork %}. Cover: {{ album.artwork | smartify }}{% endif %}</span>
{% if album.words %}<span>Lyrics: “{{ album.words }}”{% if album.translated %}, with a {{ album.translated }} translation made for the picture{% endif %}</span>
{% endif %}<span><a href="{{ album.license_page }}">{{ album.license }}</a></span></p></li>
{%- endfor %}
</ul>

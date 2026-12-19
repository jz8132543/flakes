{
  domain,
  useWidgetSubpaths ? true,
}:
let
  card =
    {
      title,
      type,
      description,
      host ? type,
      path ? "",
      widget,
      widgetPath ? "",
    }:
    let
      href = "https://${host}.${domain}${path}";
    in
    {
      ${title} = {
        inherit href description;
        icon = "${type}.png";
        widget = widget // {
          inherit type;
          url = if useWidgetSubpaths then href + widgetPath else href;
        };
      };
    };
  arr =
    {
      type,
      host ? type,
      ...
    }@args:
    card (args // { widgetPath = "/${host}"; });
in
{
  jellyfin = card {
    title = "Jellyfin";
    type = "jellyfin";
    description = "Media Server";
    path = "/jellyfin";
    widget = {
      key = "{{HOMEPAGE_VAR_JELLYFIN_GENERATED_KEY}}";
      version = 2;
      enableBlocks = true;
      enableNowPlaying = true;
      enableUser = true;
      showEpisodeNumber = true;
      expandOneStreamToTwoRows = true;
    };
  };
  jellyseerr = card {
    title = "Jellyseerr";
    type = "jellyseerr";
    host = "seerr";
    description = "Request Management";
    widget.key = "{{HOMEPAGE_VAR_JELLYSEERR_KEY}}";
  };
  sonarr = arr {
    title = "Sonarr";
    type = "sonarr";
    description = "TV Series";
    widget.key = "{{HOMEPAGE_VAR_SONARR_KEY}}";
  };
  sonarrAnime = arr {
    title = "Sonarr Anime";
    type = "sonarr";
    host = "sonarr-anime";
    description = "Anime";
    widget.key = "{{HOMEPAGE_VAR_SONARR_KEY}}";
  };
  radarr = arr {
    title = "Radarr";
    type = "radarr";
    description = "Movies";
    widget.key = "{{HOMEPAGE_VAR_RADARR_KEY}}";
    widget.enableQueue = true;
  };
  prowlarr = arr {
    title = "Prowlarr";
    type = "prowlarr";
    description = "Indexer Manager";
    widget.key = "{{HOMEPAGE_VAR_PROWLARR_KEY}}";
  };
  lidarr = arr {
    title = "Lidarr";
    type = "lidarr";
    description = "Music";
    widget.key = "{{HOMEPAGE_VAR_LIDARR_KEY}}";
  };
  qBittorrent = card {
    title = "qBittorrent";
    type = "qbittorrent";
    host = "qbit";
    description = "Torrent Client";
    widget = {
      username = "i";
      password = "{{HOMEPAGE_VAR_PASSWORD}}";
      enableLeechProgress = false;
    };
  };
}

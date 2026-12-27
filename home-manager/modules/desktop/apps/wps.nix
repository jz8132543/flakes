{
  lib,
  pkgs,
  ...
}:
let
  wpsTemplateRoot = ../../../../conf/wps;
  writerTemplate = wpsTemplateRoot + "/Normal.dotm";
  sheetTemplate = wpsTemplateRoot + "/Normal.xltx";
  slidesTemplate = wpsTemplateRoot + "/Normal.pot";
  # Default handlers and desktop MimeType fields share one source of truth.
  documentMimeTypes = {
    wps-writer = [
      "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
      "application/vnd.openxmlformats-officedocument.wordprocessingml.template"
      "application/msword"
      "application/vnd.ms-word"
      "application/msword-template"
      "application/x-msword"
      "application/vnd.ms-word.document.macroEnabled.12"
      "application/vnd.ms-word.template.macroEnabled.12"
      "application/rtf"
      "text/rtf"
      "application/vnd.oasis.opendocument.text"
      "application/vnd.oasis.opendocument.text-template"
      "application/wps-office.docx"
      "application/wps-office.doc"
      "application/wps-office.dot"
      "application/wps-office.dotx"
      "application/wps-office.wps"
      "application/wps-office.wpt"
      "application/kswps"
      "application/wps-office.uot"
      "application/wps-office.uot3"
      "application/wps-office.uott3"
      "application/wps-office.msg"
      "application/wps-office.eml"
      "application/wps-office.wpso"
      "application/wps-office.wpss"
      "x-scheme-handler/ksoqing"
      "x-scheme-handler/ksowps"
      "x-scheme-handler/ksowebstartupwps"
      "x-scheme-handler/ksodoccenter"
      "x-scheme-handler/ksowpscloudsvr"
    ];
    wps-spreadsheet = [
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
      "application/vnd.openxmlformats-officedocument.spreadsheetml.template"
      "application/vnd.ms-excel"
      "application/msexcel"
      "application/x-msexcel"
      "application/vnd.ms-excel.sheet.macroEnabled.12"
      "application/vnd.ms-excel.template.macroEnabled.12"
      "application/vnd.ms-excel.sheet.binary.macroenabled.12"
      "application/vnd.oasis.opendocument.spreadsheet"
      "application/vnd.oasis.opendocument.spreadsheet-template"
      "text/csv"
      "application/wps-office.xlsx"
      "application/wps-office.xls"
      "application/wps-office.xlt"
      "application/wps-office.xltx"
      "application/wps-office.et"
      "application/wps-office.ett"
      "application/wps-office.ets"
      "application/wps-office.eto"
      "application/wps-office.uos"
      "application/wps-office.uos3"
      "application/wps-office.uost3"
      "x-scheme-handler/ksoet"
      "x-scheme-handler/ksowebstartupet"
    ];
    wps-presentation = [
      "application/vnd.openxmlformats-officedocument.presentationml.presentation"
      "application/vnd.openxmlformats-officedocument.presentationml.slideshow"
      "application/vnd.openxmlformats-officedocument.presentationml.template"
      "application/vnd.ms-powerpoint"
      "application/mspowerpoint"
      "application/powerpoint"
      "application/x-mspowerpoint"
      "application/vnd.mspowerpoint"
      "application/vnd.ms-powerpoint.presentation.macroEnabled.12"
      "application/vnd.ms-powerpoint.slideshow.macroEnabled.12"
      "application/vnd.ms-powerpoint.template.macroEnabled.12"
      "application/vnd.oasis.opendocument.presentation"
      "application/vnd.oasis.opendocument.presentation-template"
      "application/wps-office.pptx"
      "application/wps-office.ppt"
      "application/wps-office.pot"
      "application/wps-office.potx"
      "application/wps-office.dps"
      "application/wps-office.dpt"
      "application/wps-office.dpss"
      "application/wps-office.dpso"
      "application/wps-office.uop"
      "application/wps-office.uop3"
      "application/wps-office.uopt3"
      "x-scheme-handler/ksowpp"
      "x-scheme-handler/ksowebstartupwpp"
    ];
  };
  fileAssociations =
    lib.foldlAttrs
      (
        result: name: mimeTypes:
        result // lib.genAttrs mimeTypes (_: [ "${name}.desktop" ])
      )
      {
        "application/wps-office.pdf" = [ "wps-office-pdf.desktop" ];
        "application/wps-office.ofd" = [ "wps-office-pdf.desktop" ];
        "application/wps-office.uof" = [ "wps-office-prometheus.desktop" ];
      }
      documentMimeTypes;
in
{
  home.packages = [
    pkgs.wpsoffice-cn
    # Prefer the WPS-specific .wps type and register the missing OFD extension.
    (pkgs.writeTextDir "share/mime/packages/wps-office-extra.xml" ''
      <?xml version="1.0" encoding="UTF-8"?>
      <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
        <mime-type type="application/wps-office.wps">
          <comment>WPS Writer document</comment>
          <sub-class-of type="application/vnd.ms-works"/>
          <glob pattern="*.wps" weight="80"/>
        </mime-type>
        <mime-type type="application/wps-office.ofd">
          <comment>Open Fixed-layout Document</comment>
          <sub-class-of type="application/zip"/>
          <glob pattern="*.ofd"/>
        </mime-type>
      </mime-info>
    '')
  ];

  home.file = lib.mkMerge [
    (lib.optionalAttrs (builtins.pathExists writerTemplate) {
      ".local/share/Kingsoft/office6/templates/wps/zh_CN/Normal.dotm".source = writerTemplate;
    })
    (lib.optionalAttrs (builtins.pathExists sheetTemplate) {
      ".local/share/Kingsoft/office6/templates/et/zh_CN/Normal.xltx".source = sheetTemplate;
    })
    (lib.optionalAttrs (builtins.pathExists slidesTemplate) {
      ".local/share/Kingsoft/office6/templates/wpp/zh_CN/Normal.pot".source = slidesTemplate;
    })
  ];

  home.activation.configureWps = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.wpsoffice-cn.configureWps}
  '';

  xdg.mimeApps = {
    enable = true;
    associations.added = fileAssociations;
    defaultApplications = fileAssociations;
  };

  xdg.desktopEntries = {
    wps-writer = {
      mimeType = documentMimeTypes.wps-writer;
      name = "WPS 文字";
      genericName = "WPS Writer";
      comment = "Open WPS Writer";
      exec = "${lib.getExe' pkgs.wpsoffice-cn "wps"} %F";
      icon = "wps-office2023-wpsmain";
      terminal = false;
      categories = [
        "Office"
        "WordProcessor"
      ];
    };
    wps-spreadsheet = {
      mimeType = documentMimeTypes.wps-spreadsheet;
      name = "WPS 表格";
      genericName = "WPS Spreadsheets";
      comment = "Open WPS Spreadsheets";
      exec = "${lib.getExe' pkgs.wpsoffice-cn "et"} %F";
      icon = "wps-office2023-etmain";
      terminal = false;
      categories = [
        "Office"
        "Spreadsheet"
      ];
    };
    wps-presentation = {
      mimeType = documentMimeTypes.wps-presentation;
      name = "WPS 演示";
      genericName = "WPS Presentation";
      comment = "Open WPS Presentation";
      exec = "${lib.getExe' pkgs.wpsoffice-cn "wpp"} %F";
      icon = "wps-office2023-wppmain";
      terminal = false;
      categories = [
        "Office"
        "Presentation"
      ];
    };
  };
}

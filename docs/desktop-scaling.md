# Desktop Scaling on Wayland and Xwayland

## Configuration

Desktop hosts set `environment.desktop.dpi` in their host module. It is a logical DPI value with a 96-DPI baseline, not a compositor output scale:

- `arx8`: 144 DPI for its 1.5x output scale.
- `surface`: 192 DPI for its 2x output scale.

The shared desktop module forwards this value to Home Manager's `wayland.dpi`, which writes the Xft DPI resource and supplies the existing desktop compatibility hints. A user service merges `~/.Xresources` into Xwayland after Umbriel starts; writing the file alone does not update the X server's `RESOURCE_MANAGER`. Umbriel separately advertises the active output scale to Xwayland through XSETTINGS. Keep `xwayland_native_resolution = true` to let X11 clients render against the physical output resolution instead of relying on compositor bitmap upscaling.

## WPS and Qt

The configured WPS package uses its bundled Fcitx Qt input context (`QT_IM_MODULE=fcitx`) and the XIM server hint (`XMODIFIERS=@im=fcitx`). It disables Qt's automatic scale detection in WPS only, then sets `QT_SCALE_FACTOR` in WPS launchers from the host DPI as `environment.desktop.dpi / 96` (1.5 for arx8 and 2 for surface). It does not set Qt scaling variables globally, so native Wayland Qt applications do not receive a second scale factor. This follows the tested packaging approach in [dms-starter](https://github.com/Mooling0602/dms-starter/blob/bbad7cabab392431379c61136ccb4027195ed11e/modules/home/mooling/packages.nix).

The scale factor applies to WPS's Qt widgets and fonts. Proprietary controls may still have application-specific behavior; validate the actual WPS release after relaunching. Do not compensate by setting a global Qt scale factor.

## Limitations

X11 toolkits do not all use DPI and XSETTINGS in the same way. GTK's XSETTINGS window scale is integer-valued; fractional font DPI can still be advertised, but that does not make every GTK3 control scale fractionally. Applications that ignore both XSETTINGS and `Xft.dpi` may need an application-specific setting or a native Wayland backend.

This configuration is declarative and takes effect for newly launched applications after the desktop session is restarted. Validate visual sizing in the actual application; evaluating the Nix options alone does not prove every toolkit honors the hints.

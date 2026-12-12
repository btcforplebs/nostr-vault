// Settings › Media & Cache (iPhone MediaSettingsView): Data's Low Data (net/low-data.js; videos never autoplay since NV 3.5,
// Logen 84f52f3e, so there is no Autoplay Videos switch), and Uploads' Upload Quality
// (Standard / Original, net/upload-quality.js; on the iPhone a section of Media Servers). The phone also keeps its own copies
// of media (Disable Media Cache, Keep Media For, Clear Media Cache); this page keeps none, the browser caches media
// itself, so the Cache section says where to clear it instead of offering switches that would do nothing.
import { LowDataPicker } from "../../components/LowDataPicker.jsx"
import { UploadQualityPicker } from "../../components/UploadQualityPicker.jsx"
import { Section } from "./Section.jsx"

export const CACHE_NOTE = "This page keeps no copies of images and videos: your browser caches them. To clear them, clear this site's data in your browser's settings. Your vault and your media servers are not touched."

export function MediaCachePage() {
  return (
    <>
      <Section label="Data"><LowDataPicker /></Section>
      <Section label="Uploads"><UploadQualityPicker /></Section>
      <Section label="Cache"><p class="settings-note muted small">{CACHE_NOTE}</p></Section>
    </>
  )
}

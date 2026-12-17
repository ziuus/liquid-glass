use super::GlassSurface;

pub fn find_non_overlapping_layers(surfaces: &[GlassSurface]) -> Vec<Vec<usize>> {
    let mut layers: Vec<Vec<usize>> = Vec::new();
    let mut current_layer: Vec<usize> = Vec::new();

    for (i, surface) in surfaces.iter().enumerate() {
        let [x, y, w, h] = surface.bounds;
        let is_ripple = (28.5..=29.5).contains(&surface.element_type);
        let mut overlaps_current = false;

        if !is_ripple {
            for &j in current_layer.iter() {
                if (28.5..=29.5).contains(&surfaces[j].element_type) {
                    continue;
                }
                let [ox, oy, ow, oh] = surfaces[j].bounds;
                if x < ox + ow && x + w > ox && y < oy + oh && y + h > oy {
                    overlaps_current = true;
                    break;
                }
            }
        }

        if overlaps_current {
            layers.push(current_layer);
            current_layer = vec![i];
        } else {
            current_layer.push(i);
        }
    }

    if !current_layer.is_empty() {
        layers.push(current_layer);
    }

    layers
}

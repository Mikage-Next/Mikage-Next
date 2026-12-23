// SPDX-License-Identifier: GPL-3.0-or-later
//! One library for the Rust engines that draw with wgpu. Every engine keeps
//! its own C interface (its header is in its own repository); linking the
//! crates is enough to export it. What a library can have only one of, the
//! `log` logger, is here.

extern crate cmvs_mobile;
extern crate ethornell_mobile;
extern crate mikage_silky;
extern crate rfvp;
extern crate sena_mobile;
extern crate siglus_scene_vm;
extern crate yuris_mobile;

mod logging;

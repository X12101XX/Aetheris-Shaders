// Minimal deferred pass: no GTAO / contact shadows in Nether & End.
layout(location = 0) out vec4 outAOContact;

void main() {
    outAOContact = vec4(1.0, 1.0, 0.0, 1.0);
}

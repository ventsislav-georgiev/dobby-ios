// #984: the synthetic BD-J disc's Xlet (the dobby repo's #968 proof Xlet): fills a red rectangle at 100,100, 400x200,
// alpha 200, on the disc's default HScene. disc_main.c checks the pixel at 150,150 in the ARGB overlay.
import java.awt.Color;
import java.awt.Container;
import java.awt.Graphics;
import javax.tv.xlet.Xlet;
import javax.tv.xlet.XletContext;
import org.havi.ui.HScene;
import org.havi.ui.HSceneFactory;

public class DobbyTestXlet implements Xlet {
    private HScene scene;

    public void initXlet(XletContext ctx) {}

    public void startXlet() {
        scene = HSceneFactory.getInstance().getDefaultHScene();
        Container box = new Container() {
            public void paint(Graphics g) {
                g.setColor(new Color(255, 0, 0, 200));
                g.fillRect(100, 100, 400, 200);
            }
        };
        box.setBounds(0, 0, 1920, 1080);
        scene.add(box);
        scene.setVisible(true);
        scene.repaint();
    }

    public void pauseXlet() {}

    public void destroyXlet(boolean unconditional) {
        if (scene != null) HSceneFactory.getInstance().dispose(scene);
    }
}
